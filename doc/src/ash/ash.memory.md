# ash.memory

Portable arena allocator for the Ash interpreter. It works with a caller-owned contiguous memory region and has no dependencies on Asuro, the Pascal runtime allocator, or operating system APIs.

`InitArena` aligns the supplied region to a 16-byte boundary and initializes the available space as one free block. The allocator owns metadata within that region but the host retains ownership of the backing allocation. Its capacity is supplied by the host rather than hardcoded in the interpreter.

`ArenaAlloc` rounds requested sizes to the alignment boundary, searches blocks in address order, and splits a free block if the remainder can hold another block. It returns nil for zero-size requests or insufficient available space. Every allocation is aligned to 16 bytes.

`ArenaFree` validates that the pointer is the exact start of a live allocation in the supplied arena, marks it free, and coalesces adjacent free blocks. Freeing nil succeeds. Interior pointers, foreign pointers and repeated frees fail without changing the arena. A completely released arena can serve large allocations again without requesting additional host memory.

The arena is owned by one interpreter session. The host provisions its memory at process launch and releases the backing allocation when the interpreter exits. The allocator performs no implicit growth or kernel calls.
