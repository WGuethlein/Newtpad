```c
#include <stdio.h>
#define MAX(a, b) ((a) > (b) ? (a) : (b))

/* A tiny counter. */
typedef struct counter {
    int count;
    const char *name;
} counter_t;

static int bump(counter_t *c, int by) {
    c->count += by; // add
    return c->count;
}

int main(void) {
    counter_t c = { 0, "hits\n" };
    char ch = 'x';
    for (int i = 0; i < 10 && ch != '\0'; i++) bump(&c, 0x2);
    printf("%s=%d\n", c.name, MAX(c.count, 3));
    return c.count == 20 ? 0 : -1;
}
```
