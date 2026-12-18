//! Build script: Android 静态链接 C++ 运行库。
//!
//! 生产构建不再生成或嵌入任何共享 CA；per-device CA 由运行时生成。

fn main() {
    println!("cargo:rerun-if-changed=build.rs");

    // 安卓静态链接 C++ 运行库（见 .cargo/config.toml）：NDK 把它拆成 libc++_static.a 与
    // libc++abi.a，BoringSSL 只声明了前者，异常与类型信息符号在后者里，这里补上。
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("android") {
        println!("cargo:rustc-link-lib=c++abi");
    }
}
