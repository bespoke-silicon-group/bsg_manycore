#include <stdlib.h>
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

  // The filesystem is not mounted here: crt.S does not run the constructors,
  // and open(), stat() and the other path calls mount it on first use, so a
  // program that never touches a file does not pay for the mount.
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
