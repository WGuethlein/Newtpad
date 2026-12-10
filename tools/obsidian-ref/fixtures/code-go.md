```go
package main

import (
	"fmt"
	"strings"
)

// Shape has an area.
type Shape interface {
	Area() float64
}

type Rect struct{ W, H float64 }

func (r Rect) Area() float64 { return r.W * r.H }

func main() {
	shapes := []Shape{Rect{W: 2, H: 3.5}}
	for i, s := range shapes {
		ok := s.Area() > 0 && true
		fmt.Printf("%d: %v %t\n", i, s.Area(), ok)
	}
	/* raw string */
	_ = strings.ToUpper(`raw\n`) + "\t"
	var p *Rect = nil
}
```
