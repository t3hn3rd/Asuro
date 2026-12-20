# driver.storage.fs.fat32.core

Implements FAT32 directory, allocation, open file and data operations. The public handle adapter uses the access-aware open operation, checked size query, cluster-chain truncation and flush. Clear serialises against tracked open descriptions, rejects other opens of the same file, and detaches the directory entry before freeing clusters. A failed cluster release can leave detached allocations requiring repair.
