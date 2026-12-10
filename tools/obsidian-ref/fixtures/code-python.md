```python
import re
from dataclasses import dataclass

@dataclass
class Point:
    """A 2-D point."""
    x: float = 0.0
    y: float = 1e-3

    def scale(self, k: int) -> "Point":
        # multiply both axes
        return Point(self.x * k, self.y * k)

def parse(text, strict=True):
    m = re.match(r"(\d+),(\d+)", text)
    if m is None and not strict:
        return None
    print(f"got {m.group(1)}!\n", len(text) >= 0x1F)
    return [int(v) for v in m.groups()] != False
```
