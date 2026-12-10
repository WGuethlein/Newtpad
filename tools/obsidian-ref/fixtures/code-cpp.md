```cpp
#include <vector>
#include <string>

namespace app {
template <typename T>
class Stack {
public:
    void push(const T& v) { items_.push_back(v); }
    bool empty() const noexcept { return items_.empty(); }
private:
    std::vector<T> items_;
};
}  // namespace app

int main() {
    auto s = app::Stack<std::string>{};
    s.push("hello\t" + std::to_string(42));
    /* nullptr and booleans */
    bool ok = s.empty() == false && nullptr == nullptr;
    return ok ? 0 : 1;
}
```
