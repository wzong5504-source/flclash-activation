# FlClash 0.8.92 + 激活码

基于官方 FlClash v0.8.92（GPL-3.0），只增加首次打开的激活码验证页，其余原封不动。

- `activation_gate.dart`：激活页，联网到 https://flclash.520096.xyz/api/activate 验证，一码绑一台设备，验证后本地记住。
- `.github/workflows/build-android.yml`：拉官方 v0.8.92 源码、打补丁、用 GitHub Actions 打 arm64 APK。

GPL-3.0 义务：分发修改版 APK 时需同时提供对应源码（本仓库补丁 + 官方 v0.8.92 源码）并保留许可证。
