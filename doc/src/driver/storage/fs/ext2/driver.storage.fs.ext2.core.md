# driver.storage.fs.ext2.core

Implements EXT2 inode, block allocation, directory and data operations. Zero-length truncation serialises a filesystem mutation, writes the detached empty inode and frees its former block tree. Mutation failure uses the existing volume poisoning mechanism. File size is queried from the current inode.
