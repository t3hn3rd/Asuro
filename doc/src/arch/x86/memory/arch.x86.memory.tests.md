# arch.x86.memory.tests

Unit tests for physical 4 KiB frame allocation and mixed-size virtual memory mappings. Registered with the standard test runner and recorded through `test.harness`.

The suite checks aligned distinct frames, allocation across a 4 MiB pool boundary, exclusion of whole-block allocations, invalid frees, pool reclamation, recursive-window protection, small-page translation, independent page contents, size collision handling, page-table reclamation and subsequent reuse by the large-page allocator. It dynamically allocates its frame list through the existing heap and releases all successfully allocated resources.

The user runs this suite using the normal Asuro test build.

Stack tests cover the stack reservation ceiling, the 8 MiB reservation and 16 KiB initial backing, permanent guard, unbacked growth area, exclusion of ordinary mappings and frees, disjoint simultaneous allocations, partial release rejection, reclamation and reuse.

Growth verification covers an initial 64 KiB extension, a further extension across a page-directory boundary, preservation of old stack data, zeroing of new pages, permanent guard exclusion, alignment rejection, complete reclamation and balanced allocator-operation guards.
