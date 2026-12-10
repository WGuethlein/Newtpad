```typescript
interface User {
  id: number;
  name?: string;
}

type Handler<T> = (value: T) => void;

@Component({ selector: "app-root" })
export class Store<T extends User> implements Iterable<T> {
  private items: T[] = [];
  readonly max = 0xff;

  add(item: T): boolean {
    // reject duplicates
    if (this.items.some((u) => u.id === item.id)) return false;
    this.items.push(item);
    return true;
  }
}

const s = new Store<User>();
console.log(`size: ${s.add({ id: 1 })}`, null);
```
