```java
package demo;

import java.util.List;

/** A greeter. */
@FunctionalInterface
interface Greeter { String greet(String name); }

public final class Main {
    private static final int LIMIT = 0x10;

    public static void main(String[] args) {
        Greeter g = name -> "Hi, " + name + "\n";
        List<String> names = List.of("a", "b");
        for (String n : names) {
            if (n != null && n.length() < LIMIT) System.out.println(g.greet(n));
        }
        boolean done = true; // finished
        char c = 'z';
    }
}
```
