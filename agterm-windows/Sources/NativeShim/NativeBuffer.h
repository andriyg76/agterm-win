#pragma once

// Shim-internal growable array, outside include/ so Swift never imports it.
// No STL header anywhere in the shim: Swift's Clang and the MSVC STL accept only each other's matching versions
// (yvals_core.h STL1000), so a runner with a newer MSVC than Swift's Clang fails the build.

#include <stdlib.h>
#include <string.h>

namespace shim {

// a growable array of trivially copyable items; new items are zeroed, as std::vector value-initializes them
template <typename T> class Buffer {
public:
    Buffer() = default;
    Buffer(const Buffer &) = delete;
    Buffer &operator=(const Buffer &) = delete;
    ~Buffer() { free(items); }
    T *data() const { return items; }
    size_t size() const { return count; }
    bool empty() const { return count == 0; }
    T &operator[](size_t index) const { return items[index]; }
    T *begin() const { return items; }
    T *end() const { return items + count; }
    void clear() { count = 0; }
    void reserve(size_t wanted) {
        if (wanted <= capacity) return;
        size_t next = wanted < capacity * 2 ? capacity * 2 : wanted;
        auto grown = static_cast<T *>(realloc(items, next * sizeof(T)));
        if (!grown) abort();
        items = grown;
        capacity = next;
    }
    void resize(size_t wanted) {
        reserve(wanted);
        if (wanted > count) memset(items + count, 0, (wanted - count) * sizeof(T));
        count = wanted;
    }
    void push(T item) {
        reserve(count + 1);
        items[count++] = item;
    }
    void append(const T *source, size_t length) {
        reserve(count + length);
        memcpy(items + count, source, length * sizeof(T));
        count += length;
    }
    void remove(size_t index) {
        memmove(items + index, items + index + 1, (count - index - 1) * sizeof(T));
        --count;
    }
    void swap(Buffer &other) {
        T *otherItems = other.items;
        size_t otherCount = other.count, otherCapacity = other.capacity;
        other.items = items;
        other.count = count;
        other.capacity = capacity;
        items = otherItems;
        count = otherCount;
        capacity = otherCapacity;
    }

private:
    T *items = nullptr;
    size_t count = 0, capacity = 0;
};

} // namespace shim
