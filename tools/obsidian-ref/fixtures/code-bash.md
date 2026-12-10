```bash
#!/usr/bin/env bash
set -euo pipefail

# Build every target
NAME="world"
count=0
greet() {
  local who="$1"
  echo "Hello, ${who}! (\$HOME=$HOME)"
}

for f in *.txt; do
  if [[ -f "$f" && $count -lt 10 ]]; then
    greet "$f" | tr 'a-z' 'A-Z' > /dev/null 2>&1
    count=$((count + 1))
  fi
done
exit 0
```
