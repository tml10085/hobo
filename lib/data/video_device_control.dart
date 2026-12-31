import 'dart:async';

import 'package:flutter/services.dart';

import '../platform_support.dart';

/// 视频播放器竖滑/滑块可调节的系统参数类型。
enum VideoAdjustKind { brightness, volume }

/// 视频画面比例填充模式。
enum VideoAspectMode {
  fit('fit', '适应'),
  fill('fill', '铺满裁剪'),
  r16_9('16:9', '16:9'),
  r4_3('4:3', '4:3');

  const VideoAspectMode(this.key, this.label);

  final String key;
  final String label;

  static VideoAspectMode fromKey(String? raw) {
    for (final mode in values) {
      if (mode.key == raw) return mode;
    }
    return fit;
  }
}

/// 是否应当保持屏幕常亮：播放器已就绪、正在播放、未播完且应用位于前台。
bool shouldKeepVideoScreenOn({
  required bool hasController,
  required bool isInitialized,
  required bool isPlaying,
  required bool isCompleted,
  required bool isForeground,
}) {
  return hasController &&
      isInitialized &&
      isPlaying &&
      !isCompleted &&
      isForeground;
}

/// 根据视口高度计算滑满 0→1 所需的有效竖滑距离。
double videoAdjustTrackHeight(double viewportHeight) {
  if (viewportHeight <= 0) return 220.0;
  return (viewportHeight * 0.55).clamp(160.0, 360.0).toDouble();
}

/// 将竖向拖动位移（[deltaY]，向上为负）映射为新的 `[min, max]` 比例值。
double adjustLevelByDrag({
  required double start,
  required double deltaY,
  required double trackHeight,
  double min = 0.0,
  double max = 1.0,
}) {
  if (trackHeight <= 0) return start.clamp(min, max).toDouble();
  return (start - deltaY / trackHeight).clamp(min, max).toDouble();
}

/// 将横滑位移（[deltaX]，向右为正）映射为目标播放位置。
/// 短视频（<= [maxSpan]）拖满屏幕宽对应整段时长；长视频拖满屏幕宽最多扫过 [maxSpan]，
/// 避免轻轻一划跳过十几分钟。
Duration videoScrubTarget({
  required Duration start,
  required Duration duration,
  required double deltaX,
  required double viewportWidth,
  Duration maxSpan = const Duration(seconds: 90),
}) {
  final totalMs = duration.inMilliseconds;
  if (totalMs <= 0) return Duration.zero;
  final startMs = start.inMilliseconds.clamp(0, totalMs);
  if (viewportWidth <= 0) return Duration(milliseconds: startMs);
  final spanMs = totalMs < maxSpan.inMilliseconds
      ? totalMs
      : maxSpan.inMilliseconds;
  final deltaMs = (deltaX / viewportWidth * spanMs).round();
  return Duration(milliseconds: (startMs + deltaMs).clamp(0, totalMs));
}

/// 格式化横滑定位的秒数偏移（例如 `+12s`、`-8s`、`0s`）。
String formatSeekDelta(int deltaSeconds) {
  if (deltaSeconds > 0) return '+${deltaSeconds}s';
  return '${deltaSeconds}s';
}

/// 与 Android `MainActivity` 的 `hobo/player` 通道通信，管理播放期屏幕常亮、
/// 当前窗口亮度、系统媒体音量与画中画（PiP）。非 Android 或测试环境缺省实现时静默降级。
abstract final class VideoDeviceControl {
  static const MethodChannel channel = MethodChannel('hobo/player');

  /// 供单测覆盖原生门禁；运行时在 Android 与 iOS 均启用原生播放器通道。
  static bool? debugEnabledOverride;

  static bool get isSupported =>
      debugEnabledOverride ?? (hoboRuntimeIsAndroid || hoboIsIOS);

  static int _glVideoTextureLeases = 0;

  /// 华为麒麟（HarmonyOS 4.2/4.3 等，Android 12 起）的 `OMX.hisi.*` 硬件解码器无法把
  /// 输出写进 Flutter 默认的 ImageReader 纹理面：分配输出缓冲失败，ExoPlayer 初始化
  /// 就报 `MediaCodecVideoRenderer error ... format_supported=YES`（flutter#166481 /
  /// #188560）。引擎自带的回退只覆盖 API <= 29 的 HUAWEI 设备，所以这里在
  /// [VideoPlayerController.initialize] 期间临时让引擎改用 SurfaceTexture（GL 纹理）。
  ///
  /// 该开关是进程级的：纹理在 initialize 的 create 阶段选定后不再读它，所以初始化一结束
  /// 就切回默认，避免把 WebView 等平台视图也带到 GL 纹理上（flutter#188303）。原生侧按
  /// 「有 hisi 的 video/avc 解码器且 API > 29」判断，其他机型是无害的空操作。
  static Future<T> withGlVideoTexture<T>(Future<T> Function() action) async {
    if (!isSupported || hoboIsIOS) return action();
    final lease = ++_glVideoTextureLeases;
    if (lease == 1) await _setGlVideoTexture(true);
    try {
      return await action();
    } finally {
      final remaining = --_glVideoTextureLeases;
      if (remaining == 0) await _setGlVideoTexture(false);
    }
  }

  static Future<void> _setGlVideoTexture(bool enabled) async {
    try {
      await channel.invokeMethod<void>('setGlVideoTexture', {
        'enabled': enabled,
      });
    } on Object {
      // 通道不可用时保持默认纹理路径，不阻断播放。
    }
  }

  static ValueChanged<bool>? _pipListener;

  static void setPipListener(ValueChanged<bool>? onChanged) {
    _pipListener = onChanged;
    if (onChanged == null) {
      channel.setMethodCallHandler(null);
      return;
    }
    channel.setMethodCallHandler((call) async {
      if (call.method == 'onPipChanged') {
        final args = call.arguments;
        final enabled = args is Map && args['enabled'] == true;
        _pipListener?.call(enabled);
      }
    });
  }

  static Future<bool> supportsPip() async {
    if (!isSupported) return false;
    try {
      return await channel.invokeMethod<bool>('supportsPip') ?? false;
    } on Object {
      return false;
    }
  }

  static Future<bool> enterPip({int width = 16, int height = 9}) async {
    if (!isSupported) return false;
    try {
      return await channel.invokeMethod<bool>('enterPip', {
            'width': width > 0 ? width : 16,
            'height': height > 0 ? height : 9,
          }) ??
          false;
    } on Object {
      return false;
    }
  }

  static Future<void> setKeepScreenOn(bool enabled) async {
    if (!isSupported) return;
    try {
      await channel.invokeMethod<void>('setKeepScreenOn', {'enabled': enabled});
    } on Object {
      // 忽略不支持的平台或通道异常，避免干扰播放。
    }
  }

  static Future<double> getBrightness({double fallback = 0.5}) async {
    if (!isSupported) return fallback;
    try {
      final value = await channel.invokeMethod<num>('getBrightness');
      if (value == null) return fallback;
      return value.toDouble().clamp(0.01, 1.0).toDouble();
    } on Object {
      return fallback;
    }
  }

  static Future<void> setBrightness(double value) async {
    if (!isSupported) return;
    final clamped = value.clamp(0.01, 1.0).toDouble();
    try {
      await channel.invokeMethod<double>('setBrightness', {'value': clamped});
    } on Object {
      // 忽略通道异常。
    }
  }

  static Future<void> resetBrightness() async {
    if (!isSupported) return;
    try {
      await channel.invokeMethod<void>('resetBrightness');
    } on Object {
      // 忽略通道异常。
    }
  }

  static Future<double> getVolume({double fallback = 0.5}) async {
    if (!isSupported) return fallback;
    try {
      final value = await channel.invokeMethod<num>('getVolume');
      if (value == null) return fallback;
      return value.toDouble().clamp(0.0, 1.0).toDouble();
    } on Object {
      return fallback;
    }
  }

  /// 切换后台音频播放焦点（Android AudioFocus / iOS AVAudioSession(.playback)）。
  static Future<void> setBackgroundAudio(bool enabled) async {
    if (!isSupported) return;
    try {
      await channel.invokeMethod<void>('setBackgroundAudio', {
        'enabled': enabled,
      });
    } on Object {
      // 忽略通道异常。
    }
  }

  /// 提取视频当前时间点的单帧 PNG（规避 SurfaceView 截屏黑屏）。
  static Future<Uint8List?> captureFrame({
    required String url,
    required int positionMs,
    Map<String, String> headers = const {},
  }) async {
    if (!isSupported || url.trim().isEmpty) return null;
    try {
      return await channel.invokeMethod<Uint8List>('captureFrame', {
        'url': url.trim(),
        'positionMs': positionMs < 0 ? 0 : positionMs,
        'headers': headers,
      });
    } on Object {
      return null;
    }
  }

  static Future<double> setVolume(double value) async {
    final clamped = value.clamp(0.0, 1.0).toDouble();
    if (!isSupported) return clamped;
    try {
      final applied = await channel.invokeMethod<num>('setVolume', {
        'value': clamped,
      });
      return applied?.toDouble().clamp(0.0, 1.0).toDouble() ?? clamped;
    } on Object {
      return clamped;
    }
  }
}
