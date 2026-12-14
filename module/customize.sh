#!/system/bin/sh

SKIPUNZIP=0

ui_print "*******************************"
ui_print "  荣耀统一认证 · 人脸（Zygisk）"
ui_print "*******************************"

if [ ! -f "$MODPATH/zygisk/arm64-v8a.so" ]; then
  abort "! 缺少 zygisk/arm64-v8a.so，打包脚本没跑成功"
fi

set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/zygisk/arm64-v8a.so" 0 0 0644

ui_print "- 安装完成，重启后生效"
ui_print "- 生效范围：com.hihonor.coauthservice（USB 传输/安装验证弹窗）"
ui_print "- 卸载：删除本模块后重启即可恢复原样"
