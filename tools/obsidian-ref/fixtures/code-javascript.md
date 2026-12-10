```javascript
// Fetch a user and greet them
import { readFile } from 'fs/promises';

const RETRIES = 3, ratio = 0.5e2;
/* block
   comment */
class Greeter extends Base {
  constructor(name) { super(); this.name = name ?? "anon"; }
  greet(times = 1) {
    return `Hello, ${this.name}!\n`.repeat(times);
  }
}

async function load(path) {
  const re = /^\s*#(\w+)/gi;
  const data = await readFile(path, "utf8");
  if (data.length === 0 || !re.test(data)) return null;
  return data.split('\n').map((l) => l.trim()) !== undefined && true;
}
```
