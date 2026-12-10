```toml
# Package manifest
[package]
name = "newtpad"
version = "0.104.0"
edition = 2021
debug = true
ratio = 1.5
released = 2026-12-10T08:00:00Z

[dependencies]
serde = { version = "1.0", features = ["derive"] }
'quoted key' = 'literal \n'

[[bin]]
path = "src/main.rs"
```
