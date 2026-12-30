fn main() {
    println!("cargo:rerun-if-changed=onyx.ico");
    let mut res = winresource::WindowsResource::new();
    res.set_icon("onyx.ico").set("ProductName", "Onyx").set("FileDescription", "Onyx");
    res.compile().expect("the icon could not be added");
}
