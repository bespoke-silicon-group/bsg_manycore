
#include "bsg_manycore.h"
#include "bsg_set_tile_x_y.h"

// Width of a coordinate within a pod n tiles wide or high
#define BSG_POD_SUBCORD_WIDTH(n) ((n) <= 1 ? 0 : 32 - __builtin_clz((n) - 1))

void bsg_set_tile_x_y()
{
  volatile int *bsg_x_v = &__bsg_x;
  volatile int *bsg_y_v = &__bsg_y;

  bsg_remote_int_ptr grp_org_x_p;
  bsg_remote_int_ptr grp_org_y_p;

  // everybody stores to tile 0,0
  bsg_remote_store(0,0,bsg_x_v,0);
  bsg_remote_store(0,0,bsg_y_v,0);

  bsg_wait_while(*bsg_x_v < 0);
  bsg_wait_while(*bsg_y_v < 0);

  if (!*bsg_x_v && !*bsg_y_v)
    for (int x = 0; x < bsg_tiles_X; x++)
      for (int y = 0; y < bsg_tiles_Y; y++)
      {
        bsg_remote_store(x,y,bsg_x_v,x);
        bsg_remote_store(x,y,bsg_y_v,y);
      }

  grp_org_x_p = bsg_remote_ptr_control( __bsg_x, __bsg_y, CSR_TGO_X );
  grp_org_y_p = bsg_remote_ptr_control( __bsg_x, __bsg_y, CSR_TGO_Y );

  // __bsg_grp_org_x/y are the global coordinates of the group's origin
  // tile, as the CUDA-lite runtime sets them and bsg_cuda_print_stat_*()
  // needs them. The TGO CSRs hold the origin's coordinates within the pod,
  // and CFG_POD, {pod y, pod x}, holds this tile's own pod after reset.
  int cfg_pod;
  asm volatile ("csrr %0, 0x360" : "=r" (cfg_pod));
  const int x_sub = BSG_POD_SUBCORD_WIDTH(bsg_global_X);
  const int y_sub = BSG_POD_SUBCORD_WIDTH(bsg_global_Y);
  const int pod_x = cfg_pod & ((1 << (GLOBAL_X_CORD_WIDTH - x_sub)) - 1);
  const int pod_y = cfg_pod >> (GLOBAL_X_CORD_WIDTH - x_sub);
  __bsg_grp_org_x = (pod_x << x_sub) | * grp_org_x_p;
  __bsg_grp_org_y = (pod_y << y_sub) | * grp_org_y_p;
  __bsg_id = __bsg_y * bsg_tiles_X + __bsg_x;
  __bsg_grid_dim_x = 1;
  __bsg_grid_dim_y = 1;
  __bsg_tile_group_id_x = 0;
  __bsg_tile_group_id_y = 0;
  __bsg_tile_group_id = 0;
}
