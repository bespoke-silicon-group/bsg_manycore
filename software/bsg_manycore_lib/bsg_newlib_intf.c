#include <stdlib.h>
#include <dramfs/dramfs_fs.h>
#include <dramfs/dramfs_intf.h>

#include "bsg_manycore.h"
#include "bsg_set_tile_x_y.h"

#ifdef __spike__
#include "spike.h"
#endif

void dramfs_init(void) {
  #ifdef __spike__
    replace_spike_call(set_tile_x_y);
  #else
    bsg_set_tile_x_y();
  #endif

  // Init file system. libgloss-dramfs marks dramfs_fs_init() as a
  // constructor, but the manycore crt.S does not run __libc_init_array, so
  // it is called explicitly here. It mounts the LFS image (if one was linked
  // in via lfs.c) and calls exit() itself on failure.
  dramfs_fs_init();
}

void dramfs_exit(int exit_status) {
  if(exit_status == EXIT_SUCCESS) {
    #ifdef __spike__
      replace_spike_call(finish);
    #else
      bsg_finish();
    #endif
  } else {
    #ifdef __spike__
      replace_spike_call(fail);
    #else
      bsg_fail();
    #endif
  }
}

void dramfs_sendchar(int ch) {
  #ifdef __spike__
    replace_spike_call(putchar, ch);
  #else
    bsg_putchar(ch);
  #endif
}
