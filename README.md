# Private-SDK-Blocker-Mount-
一个 Magisk / KernelSU / APatch 模块：用 bind mount / tmpfs 在应用所在 zygote/usap 的 mount namespace 中覆盖指定目录（或文件），让应用看不到腾讯 X5/TBS、UC/U4、字节等内置私有 WebView/SDK 的数据目录，从而尽量回落到系统 WebView。不移动、不复制、不删除应用原始数据；禁用或卸载时只做 umount，原目录立即恢复原样。
