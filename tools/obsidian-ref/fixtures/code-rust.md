```rust
use std::collections::HashMap;

/// A counter of words.
#[derive(Debug, Default)]
pub struct Counter {
    counts: HashMap<String, usize>,
}

impl Counter {
    pub fn add(&mut self, word: &str) -> usize {
        let n = self.counts.entry(word.to_string()).or_insert(0);
        *n += 1; // bump
        *n
    }
}

fn main() {
    let mut c = Counter::default();
    let total: u64 = 0x2a;
    println!("{} {:?}", c.add("hi\n"), Some('x'));
    if total >= 42 && true { /* done */ }
}
```
