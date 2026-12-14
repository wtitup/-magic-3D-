// Zygisk module: 让荣耀统一认证（coauthservice）的验证弹窗带上人脸
//
// 在 com.hihonor.coauthservice 进程里，用 LSPlant 把
//   com.hihonor.unifiedauthwidget.common.AuthenticationParams.parse(Bundle)
// 挂掉，把 Bundle 的 auth_biometricType 改成 7（1|2|4 = 锁屏凭据|人脸|指纹），
// 再照常调用原方法；另外把 getBiometricType() 也挂上做兜底（防止开机时
// parse 已经执行、钩子装晚了）。
//
// 依赖：LSPlant(静态) + DexBuilder(静态) + Dobby(静态) + xDL。

#include <jni.h>
#include <android/log.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#include <chrono>
#include <cstring>
#include <memory>
#include <string>
#include <thread>

#include <dobby.h>
#include "hooker_dex.h"
#include "lsplant.hpp"
#include "xdl.h"
#include "zygisk.hpp"

#define LOG_TAG "HonorFaceZ"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)

namespace {

constexpr const char *kTargetProcess = "com.hihonor.coauthservice";
constexpr const char *kTargetClass = "com.hihonor.unifiedauthwidget.common.AuthenticationParams";
constexpr const char *kHookerClass = "com.zhuzi.honorface.zygisk.CoAuthHooker";

JavaVM *g_vm = nullptr;
JNIEnv *g_env = nullptr;
bool g_target = false;
bool g_hooked = false;
std::string g_module_dir;

std::unique_ptr<void, decltype(&xdl_close)> g_art{nullptr, xdl_close};

std::string ProcessName() {
    char buffer[256] = {0};
    int fd = open("/proc/self/cmdline", O_RDONLY);
    if (fd < 0) {
        return {};
    }
    ssize_t len = read(fd, buffer, sizeof(buffer) - 1);
    close(fd);
    if (len <= 0) {
        return {};
    }
    return std::string(buffer, strnlen(buffer, static_cast<size_t>(len)));
}

std::string ResolveDir(int fd) {
    if (fd < 0) {
        return {};
    }
    char path[512] = {0};
    char link[64];
    snprintf(link, sizeof(link), "/proc/self/fd/%d", fd);
    ssize_t len = readlink(link, path, sizeof(path) - 1);
    if (len <= 0) {
        return {};
    }
    path[len] = '\0';
    return path;
}

uintptr_t PageAlign(uintptr_t value) {
    static const uintptr_t page = static_cast<uintptr_t>(sysconf(_SC_PAGESIZE));
    return value & ~(page - 1);
}

uintptr_t PageAlignUp(uintptr_t value) {
    static const uintptr_t page = static_cast<uintptr_t>(sysconf(_SC_PAGESIZE));
    return (value + page - 1) & ~(page - 1);
}

void MakeExecutable(void *target, size_t len) {
    auto start = PageAlign(reinterpret_cast<uintptr_t>(target));
    auto end = PageAlignUp(reinterpret_cast<uintptr_t>(target) + len);
    mprotect(reinterpret_cast<void *>(start), end - start, PROT_READ | PROT_WRITE | PROT_EXEC);
}

void *InlineHooker(void *target, void *hooker) {
    MakeExecutable(target, 4);
    void *original = nullptr;
    if (DobbyHook(target, hooker, &original) == 0 && original != nullptr) {
        return original;
    }
    return nullptr;
}

bool InlineUnhooker(void *func) { return DobbyDestroy(func) == 0; }

bool InitLsplant(JNIEnv *env) {
    g_art.reset(xdl_open("libart.so", XDL_DEFAULT));
    if (!g_art) {
        LOGE("xdl_open libart.so failed");
        return false;
    }
    lsplant::InitInfo info{
        .inline_hooker = InlineHooker,
        .inline_unhooker = InlineUnhooker,
        .art_symbol_resolver =
            [](std::string_view symbol) -> void * {
                return xdl_sym(g_art.get(), symbol.data(), nullptr)
                           ?: xdl_dsym(g_art.get(), symbol.data(), nullptr);
            },
        .art_symbol_prefix_resolver = nullptr,
    };
    bool ok = lsplant::Init(env, info);
    LOGI("lsplant init: %d", ok);
    return ok;
}

jobject WaitForApplication(JNIEnv *env) {
    jclass at = env->FindClass("android/app/ActivityThread");
    if (!at) {
        return nullptr;
    }
    jmethodID current = env->GetStaticMethodID(at, "currentActivityThread",
                                               "()Landroid/app/ActivityThread;");
    jmethodID get_app = env->GetMethodID(at, "getApplication", "()Landroid/app/Application;");
    if (!current || !get_app) {
        return nullptr;
    }
    for (int i = 0; i < 6000; ++i) {  // 最长 60s，10ms 一次
        jobject thread = env->CallStaticObjectMethod(at, current);
        if (thread != nullptr) {
            jobject app = env->CallObjectMethod(thread, get_app);
            env->DeleteLocalRef(thread);
            if (app != nullptr) {
                return app;
            }
        }
        env->ExceptionClear();
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }
    return nullptr;
}

void DoHook() {
    JNIEnv *env = nullptr;
    if (g_vm->AttachCurrentThread(&env, nullptr) != JNI_OK) {
        LOGE("AttachCurrentThread failed");
        return;
    }

    // LSPlant 初始化必须在应用起来之后（过早会失败），所以要等 Application。
    jobject app = WaitForApplication(env);
    if (!app) {
        LOGE("application not ready, give up");
        return;
    }
    if (!InitLsplant(env)) {
        return;
    }

    jclass context_cls = env->FindClass("android/content/Context");
    jmethodID get_loader = env->GetMethodID(context_cls, "getClassLoader",
                                            "()Ljava/lang/ClassLoader;");
    jobject app_loader = env->CallObjectMethod(app, get_loader);
    if (!app_loader) {
        LOGE("no classloader");
        return;
    }

    // 模块目录在 /data/adb 下，app 进程读不了；dex 已嵌进 .so，
    // 这里写到应用自己的 cache 目录再加载。
    jclass file_cls = env->FindClass("java/io/File");
    jmethodID get_cache = env->GetMethodID(context_cls, "getCacheDir", "()Ljava/io/File;");
    jmethodID get_path = env->GetMethodID(file_cls, "getAbsolutePath", "()Ljava/lang/String;");
    jobject cache_file = env->CallObjectMethod(app, get_cache);
    auto cache_path = (jstring) env->CallObjectMethod(cache_file, get_path);
    const char *cache_chars = env->GetStringUTFChars(cache_path, nullptr);
    std::string dex_path = std::string(cache_chars) + "/honorface_hooker.dex";
    env->ReleaseStringUTFChars(cache_path, cache_chars);

    unlink(dex_path.c_str());
    int fd = open(dex_path.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) {
        LOGE("cannot write hooker dex");
        return;
    }
    ssize_t written = write(fd, kHookerDex, kHookerDexLen);
    close(fd);
    chmod(dex_path.c_str(), 0400);  // Android 14+ 只允许从只读文件加载 dex
    if (written != static_cast<ssize_t>(kHookerDexLen)) {
        LOGE("short write for hooker dex");
        return;
    }

    jclass dex_loader_cls = env->FindClass("dalvik/system/DexClassLoader");
    jmethodID dex_ctor = env->GetMethodID(dex_loader_cls, "<init>",
                                          "(Ljava/lang/String;Ljava/lang/String;"
                                          "Ljava/lang/String;Ljava/lang/ClassLoader;)V");
    jobject dex_loader = env->NewObject(dex_loader_cls, dex_ctor,
                                        env->NewStringUTF(dex_path.c_str()), nullptr, nullptr,
                                        app_loader);
    if (!dex_loader) {
        LOGE("DexClassLoader failed");
        env->ExceptionClear();
        return;
    }

    jclass loader_cls = env->FindClass("java/lang/ClassLoader");
    jmethodID load_class = env->GetMethodID(loader_cls, "loadClass",
                                            "(Ljava/lang/String;)Ljava/lang/Class;");
    auto load = [&](const char *name) -> jclass {
        auto cls = reinterpret_cast<jclass>(env->CallObjectMethod(
                dex_loader, load_class, env->NewStringUTF(name)));
        if (env->ExceptionCheck()) {
            env->ExceptionClear();
            return nullptr;
        }
        return cls;
    };

    jclass hooker_cls = load(kHookerClass);
    if (!hooker_cls) {
        LOGE("hooker class not found");
        return;
    }
    jmethodID hooker_ctor = env->GetMethodID(hooker_cls, "<init>", "()V");
    jmethodID parse_callback = env->GetMethodID(hooker_cls, "handle",
                                                "([Ljava/lang/Object;)Ljava/lang/Object;");
    jmethodID type_callback = env->GetMethodID(hooker_cls, "handleBiometricType",
                                               "([Ljava/lang/Object;)Ljava/lang/Object;");
    if (!parse_callback || !type_callback) {
        LOGE("hooker methods missing");
        return;
    }
    jobject parse_hooker = env->NewObject(hooker_cls, hooker_ctor);
    jobject type_hooker = env->NewObject(hooker_cls, hooker_ctor);
    jobject parse_callback_method = env->ToReflectedMethod(hooker_cls, parse_callback, JNI_FALSE);
    jobject type_callback_method = env->ToReflectedMethod(hooker_cls, type_callback, JNI_FALSE);

    auto target_cls = reinterpret_cast<jclass>(env->CallObjectMethod(
            app_loader, load_class, env->NewStringUTF(kTargetClass)));
    if (!target_cls || env->ExceptionCheck()) {
        env->ExceptionClear();
        LOGE("target class not found");
        return;
    }

    jmethodID parse = env->GetStaticMethodID(
            target_cls, "parse",
            "(Landroid/os/Bundle;)Lcom/hihonor/unifiedauthwidget/common/AuthenticationParams;");
    jmethodID get_type = env->GetMethodID(target_cls, "getBiometricType", "()I");
    if (!parse || !get_type) {
        env->ExceptionClear();
        LOGE("target methods missing");
        return;
    }
    jobject parse_method = env->ToReflectedMethod(target_cls, parse, JNI_TRUE);
    jobject get_type_method = env->ToReflectedMethod(target_cls, get_type, JNI_FALSE);

    jobject backup = lsplant::Hook(env, parse_method, parse_hooker, parse_callback_method);
    if (!backup) {
        LOGE("hook parse failed");
        return;
    }
    jfieldID backup_field = env->GetFieldID(hooker_cls, "backup",
                                            "Ljava/lang/reflect/Method;");
    env->SetObjectField(parse_hooker, backup_field, backup);

    // 兜底：parse 在钩子装好之前已经跑过时，界面仍会调用 getBiometricType()。
    if (!lsplant::Hook(env, get_type_method, type_hooker, type_callback_method)) {
        LOGE("hook getBiometricType failed");
    }

    g_hooked = true;
    LOGI("hooked AuthenticationParams (parse + getBiometricType) -> 7");
}

class HonorModule : public zygisk::ModuleBase {
public:
    void onLoad(zygisk::Api *api, JNIEnv *env) override {
        this->api = api;
        g_env = env;
        env->GetJavaVM(&g_vm);
    }

    void preAppSpecialize(zygisk::AppSpecializeArgs *args) override {
        (void) args;
        std::string name = ProcessName();
        g_target = (name == kTargetProcess);
        if (g_target) {
            g_module_dir = ResolveDir(api->getModuleDir());
            LOGI("target process: %s", name.c_str());
        }
    }

    void postAppSpecialize(const zygisk::AppSpecializeArgs *) override {
        if (!g_target || g_hooked) {
            return;
        }
        std::thread(DoHook).detach();
    }

private:
    zygisk::Api *api = nullptr;
};

}  // namespace

REGISTER_ZYGISK_MODULE(HonorModule)
