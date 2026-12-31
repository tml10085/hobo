<div align="center">

<img src="docs/assets/icon-192.png" width="88" height="88" alt="Hobox Logo" />

# Hobox

**清爽、无广告的第三方微博客户端 —— 基于开源项目 [Hobo](https://github.com/ashshay/hobo) 修改**

Flutter 编写，MD Glass 设计（Prism 液态玻璃 × Material 3），无遥测、无中转，账号凭据只存在你自己的设备上。

[📦 下载最新版](https://github.com/tml10085/hobox/releases/latest/download/hobo-arm64.apk) · [🗂️ 全部版本](https://github.com/tml10085/hobox/releases) · [🏠 原项目 Hobo](https://github.com/ashshay/hobo)

</div>

---

## Hobox 是什么

Hobox 是 [ashshay/hobo](https://github.com/ashshay/hobo) 的一个分支（fork）。它保留了 Hobo 的全部功能，并会定期合入上游更新。在此基础上，Hobox 按自己的使用习惯做了一些调整，修了一些在特定网络下才会出现的问题，并用 GitHub Actions 自动构建、发布固定签名的安装包。

感谢 Hobo 原作者的工作。Hobox 的大部分功能和设计都来自 Hobo。

## 和原版 Hobo 的不同

**体验调整**

- **底栏四页可左右滑动切换**（微博 / 发现 / 消息 / 我）。页内有分栏时先切分栏，滑到头再切底栏页；可在「设置 → 布局与导航」里关闭。
- 开着左右滑动切换时，首页栏目不循环，滑到最后一栏再滑就进入「发现」；关掉后按原版方式首尾循环。
- **发现页「推荐博文」排在「热搜」前面**，默认打开推荐博文。
- 去掉了软件交流群的页面和首次启动弹窗。

**问题修复**

- 部分网络下图片、头像 403 加载不出来：图床来源页改为 `weibo.com`，被拒时再不带来源页重试。
- 弱网下图片偶尔加载失败后一直显示失败图标：现在会自动重试。
- 没设头像的用户显示失败图标：微博接口给的默认头像地址是坏的，现已改写为可用地址。
- 删除草稿后紧接着存带图草稿，新图片可能被误删：已修复。

**发布与更新**

- 每次推送到 `main` 都会自动跑静态检查和全部测试，通过后打包并发布 Release。
- 安装包使用**固定签名**，后续版本可以直接覆盖安装，数据保留。
- App 内「检查更新」会查 Hobox 自己的 Releases。

## 功能一览

Hobox 继承 Hobo 的全部功能，主要包括：

- 多栏目信息流（关注、推荐、特别关注、分组等），跟手左右滑切栏
- 微博详情、楼中楼评论、编辑历史、投票
- 看图（含实况图）、视频多清晰度与倍速、长图分享
- 消息、通知中心、私信、热搜、推荐博文、超话签到
- 多账号切换、在线收藏同步、屏蔽规则、本地备份
- Prism / Material 3 双设计语言、液态玻璃、Monet 取色、自定义背景
- 平板与折叠屏双栏模式

完整介绍见 [Hobo 项目主页](https://ashshay.github.io/hobo/) 和原项目的 [更新日志](docs/)。

## 界面预览

<table>
  <tr>
    <td width="33%" align="center">
      <img src="docs/assets/shot-feed.webp" alt="信息流" /><br/>
      <sub><b>信息流</b></sub>
    </td>
    <td width="33%" align="center">
      <img src="docs/assets/shot-detail.webp" alt="微博详情" /><br/>
      <sub><b>微博详情</b></sub>
    </td>
    <td width="33%" align="center">
      <img src="docs/assets/shot-comments.webp" alt="评论区" /><br/>
      <sub><b>评论区</b></sub>
    </td>
  </tr>
  <tr>
    <td width="33%" align="center">
      <img src="docs/assets/shot-discover.webp" alt="发现页" /><br/>
      <sub><b>发现页</b></sub>
    </td>
    <td width="33%" align="center">
      <img src="docs/assets/shot-profile.webp" alt="个人主页" /><br/>
      <sub><b>个人主页</b></sub>
    </td>
    <td width="33%" align="center">
      <img src="docs/assets/shot-settings.webp" alt="设置页" /><br/>
      <sub><b>设置页</b></sub>
    </td>
  </tr>
</table>

<sub>截图来自原项目 Hobo，界面基本一致。</sub>

## 安装与升级

在手机浏览器打开下面的链接，下载后安装即可。这个链接始终指向最新版：

**https://github.com/tml10085/hobox/releases/latest/download/hobo-arm64.apk**

- 仅提供 `arm64-v8a` 安装包，适合绝大多数现代安卓手机。系统要求 Android 7.0 及以上。
- 装好后，在「设置 → 应用更新」里检查更新即可升级到新版本。
- 包名仍是 `com.hobo.app`，但签名和原版 Hobo 不同，所以**不能直接覆盖安装在原版 Hobo 上**。如果手机上装着原版，先在「设置 → 数据、缓存与网络 → 本地备份与恢复」里导出备份，卸载原版，再安装 Hobox 并导入备份（登录 Cookie 不在备份里，需要重新登录）。
- 暂不提供 iOS 安装包。

## 开发与构建

<details>
<summary>展开查看</summary>

### 自动构建

`.github/workflows/android.yml` 在每次推送到 `main` 时运行：

1. `flutter analyze` 静态检查
2. 分 4 组并行跑全部测试
3. 用固定签名打包 arm64 安装包，校验签名证书指纹
4. 发布 Release，标签形如 `v2.1.5.56013`（版本号 + 构建号），只保留最近 5 个版本

构建号 = `pubspec.yaml` 里的 `+N` × 1000 + 本次运行序号，保证每次构建都比上一次大，App 内更新能识别。

签名所需的仓库 Secrets：

| Secret | 内容 |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | PKCS12 签名文件的 base64 |
| `ANDROID_KEYSTORE_PASSWORD` | 签名文件密码 |
| `ANDROID_KEY_ALIAS` | 密钥别名 |

签名文件和密码不在仓库里。**丢失签名文件后，新版本将无法覆盖安装旧版本**，请务必另行备份。

### 本地构建

`prism_ui` 与 `dynamic_color` 已内联在 `packages/` 下：

```bash
# 需要 Flutter SDK（3.47.6 / Dart 3.13+）与 JDK 17
flutter pub get
flutter analyze --no-fatal-infos
flutter test
flutter build apk --release --target-platform android-arm64
```

本地没有配置签名时，release 包会退回 debug 签名，无法覆盖安装 CI 发布的版本。

### 同步上游

```bash
git remote add upstream https://github.com/ashshay/hobo.git
git fetch upstream
git merge upstream/main
```

合并时需要保留 Hobox 的改动：检查更新地址、发现页顺序、底栏滑动切换、显示名，以及本 README。

</details>

## 致谢

- [**ashshay/hobo**](https://github.com/ashshay/hobo)：Hobox 的上游项目，几乎所有功能与设计都来自它。
- **Cobo**：Hobo 的微博接口与容错规则参考来源。
- [**FlClash / prism_ui**](https://github.com/chen08209/prism_ui)：液态玻璃与核心交互组件。

## 开源许可

Hobox 是 Hobo 的修改版，与上游一样遵循 **GNU General Public License v3.0**（见 [`LICENSE`](LICENSE) 与 [`THIRD-PARTY-NOTICES.md`](THIRD-PARTY-NOTICES.md)）。
