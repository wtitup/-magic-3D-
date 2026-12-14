package com.zhuzi.honorface.zygisk;

import android.os.Bundle;

/**
 * LSPlant 的回调宿主：
 * - handle(Object[]) 替代 AuthenticationParams.parse(Bundle)，改参数后调原方法；
 * - handleBiometricType(Object[]) 替代 AuthenticationParams.getBiometricType()，直接返回 7。
 */
public final class CoAuthHooker {

    /** 原方法（java.lang.reflect.Method），由 native 在 Hook 后写入。 */
    public java.lang.reflect.Method backup;

    public Object handle(Object[] args) throws Throwable {
        if (args != null && args.length > 0 && args[0] instanceof Bundle) {
            // 1 = 锁屏凭据(PIN/图案/密码)，2 = 人脸，4 = 指纹
            ((Bundle) args[0]).putInt("auth_biometricType", 7);
        }
        if (backup == null) {
            return null;
        }
        return backup.invoke(null, args);
    }

    public Object handleBiometricType(Object[] args) {
        return 7;
    }
}
