```yaml
# CI config
name: build
on:
  push:
    branches: [main, "release/*"]
env:
  DEBUG: false
  RETRIES: 3
  RATIO: 0.75
  EMPTY: null
jobs:
  test:
    runs-on: windows-latest
    steps:
      - uses: actions/checkout@v4
      - run: |
          echo "multi"
          echo 'line'
anchors: &base { a: 1 }
ref: *base
```
