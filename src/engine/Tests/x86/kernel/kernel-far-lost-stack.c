// Long-mode kernel far jump just after LGDT took away the entry that SS was
// loaded from. Mirrors the boot loader GRUB, which starts Linux this way: the
// jump keeps SS and must not read its entry again.
#define TEST_KERNEL_FAR_JUMPS 1
#define TEST_KERNEL_FAR_LOST_SS 1
#include "descriptor-widths.c"
