`ifndef BSG_MANYCORE_DEFINES_VH
`define BSG_MANYCORE_DEFINES_VH

/**
 *    bsg_manycore_defines.vh
 *
 *    The mother of all SV definitions in bsg_manycore.
 *
 */

  `include "bsg_defines.sv"
  `include "bsg_noc_links.svh"

  //  Declare fwd and rev packet
  //
  //  Request Packet (fwd)
  //  addr         :  EPA (word address)
  //  op           :  packet opcode 
  //  reg_id       :  This field is unionized with bsg_manycore_packet_reg_id_u.
  //                  For remote load/atomic (e_remote_load/e_remote_amo*), this field contains reg_id (rd), which gets returned by the return packet.
  //                  For e_cache_op, this field contains bsg_manycore_cache_op_type_e.
  //                  For e_remote_sw, this field contains reg_id.
  //                  For e_remote_store, this field contains store mask. reg_id for tracking is placed in unmasked bytes of payload.
  //  payload      :  for store and amo, this is the store data. for load, it contains load info.
  //  src_y_cord   :  y-cord, origin of this packet
  //  src_x_cord   :  x_cord, origin of this packet
  //  y_cord       :  y-cord of the destination
  //  x_cord       :  x-cord of the destination
  //
  //  Return Packet (rev)
  //  pkt_type     :  return pkt type
  //  data         :  load data
  //  reg_id       :  reg_id in all responses should return the same reg_id in the request packet,
  //                  except for e_remote_store and e_cache_op, where reg_id is used as store mask, or cache op.
  //                  For e_remote_store and e_cache_op, some AND-OR decoding is neede to retrieve the reg_id from the payload.
  //                  Basically, OR all the 5 LSBs of unmasked bytes.
  //  y_cord       :  y-cord of the destination
  //  x_cord       :  x-cord of the destination
  `define declare_bsg_manycore_packet_s(addr_width_mp,data_width_mp,x_cord_width_mp,y_cord_width_mp) \
    typedef struct packed {                                                    \
      bsg_manycore_return_packet_type_e pkt_type;                              \
      logic [data_width_mp-1:0] data;                                          \
      logic [bsg_manycore_reg_id_width_gp-1:0] reg_id;                         \
      logic [y_cord_width_mp-1:0] y_cord;                                      \
      logic [x_cord_width_mp-1:0] x_cord;                                      \
    } bsg_manycore_return_packet_s;                                            \
                                                                               \
    typedef union packed {                                                               \
      logic [data_width_mp-1:0] data;                                                    \
      struct packed {                                                                    \
        logic [data_width_mp-$bits(bsg_manycore_load_info_s)-1:0] reserved;              \
        bsg_manycore_load_info_s load_info;                                              \
      } load_info_s;                                                                     \
    } bsg_manycore_packet_payload_u;                                                     \
                                                                                \
    typedef union packed {                                                      \
      bsg_manycore_cache_op_type_e cache_op;                                    \
      struct packed {                                                           \
        logic [bsg_manycore_reg_id_width_gp-(data_width_mp>>3)-1:0] unused;     \
        logic [(data_width_mp>>3)-1:0] mask;                                    \
      } store_mask_s;                                                           \
      logic [bsg_manycore_reg_id_width_gp-1:0] reg_id;                          \
    } bsg_manycore_packet_reg_id_u;                                             \
                                                                        \
    typedef struct packed {                                             \
       logic [addr_width_mp-1:0] addr;                                  \
       bsg_manycore_packet_op_e op_v2;                                  \
       bsg_manycore_packet_reg_id_u reg_id;                             \
       bsg_manycore_packet_payload_u payload;                           \
       logic [y_cord_width_mp-1:0] src_y_cord;                          \
       logic [x_cord_width_mp-1:0] src_x_cord;                          \
       logic [y_cord_width_mp-1:0] y_cord;                              \
       logic [x_cord_width_mp-1:0] x_cord;                              \
    } bsg_manycore_packet_s
  
  `define bsg_manycore_return_packet_width(x_cord_width_mp,y_cord_width_mp,data_width_mp) \
    ($bits(bsg_manycore_return_packet_type_e)+data_width_mp+bsg_manycore_reg_id_width_gp+x_cord_width_mp+y_cord_width_mp)

  `define bsg_manycore_packet_width(addr_width_mp,data_width_mp,x_cord_width_mp,y_cord_width_mp) \
    (addr_width_mp+$bits(bsg_manycore_packet_op_e)+bsg_manycore_reg_id_width_gp+data_width_mp+(2*(y_cord_width_mp+x_cord_width_mp)))



  // declare manycore link interface
  //
  //  A link carries requests (fwd) and responses (rev). Requests are routed X then
  //  Y and responses Y then X, so a link can leave out a coordinate that the node
  //  receiving it knows:
  //  - a request on a row link (W, E, ruche X, and from an endpoint to its router)
  //    is in its source row, so it leaves out src_y_cord;
  //  - a request on a column link (N, S, ruche Y, and from a router to its endpoint)
  //    is in its destination column, so it leaves out x_cord;
  //  - a response on a W, E or ruche X link is in its destination row, so it leaves
  //    out y_cord. Responses on every other link keep every field.
  //  bsg_manycore_mesh_node restores the coordinates of everything it receives and
  //  leaves them out of everything it sends. An endpoint must be connected to a
  //  router's P port, and puts its own x back into every request it receives.
  //
  //  bsg_manycore_row_link_sif_s is the W, E and ruche X link.
  //  bsg_manycore_link_sif_s is every other link: N, S, ruche Y, and the proc link
  //  between an endpoint and its router, whose requests use the row format in one
  //  direction and the column format in the other. That needs x_cord_width ==
  //  y_cord_width.
  `define bsg_manycore_link_fwd_width(addr_width_mp,data_width_mp,x_cord_width_mp,y_cord_width_mp) \
    (`bsg_manycore_packet_width(addr_width_mp,data_width_mp,x_cord_width_mp,y_cord_width_mp)-y_cord_width_mp)

  `define bsg_manycore_link_sif_width(addr_width_mp,data_width_mp,x_cord_width_mp,y_cord_width_mp) \
    ( `bsg_ready_and_link_sif_width(`bsg_manycore_link_fwd_width(addr_width_mp,data_width_mp,x_cord_width_mp,y_cord_width_mp)) \
    + `bsg_ready_and_link_sif_width(`bsg_manycore_return_packet_width(x_cord_width_mp,y_cord_width_mp,data_width_mp)))

  `define declare_bsg_manycore_fwd_link_sif_s(addr_width_mp,data_width_mp,x_cord_width_mp,y_cord_width_mp) \
    `declare_bsg_ready_and_link_sif_s(`bsg_manycore_link_fwd_width(addr_width_mp,data_width_mp,x_cord_width_mp,y_cord_width_mp),bsg_manycore_fwd_link_sif_s)

  `define declare_bsg_manycore_rev_link_sif_s(x_cord_width_mp,y_cord_width_mp,data_width_mp) \
    `declare_bsg_ready_and_link_sif_s(`bsg_manycore_return_packet_width(x_cord_width_mp,y_cord_width_mp,data_width_mp),bsg_manycore_rev_link_sif_s)


  // Users should use this macro to declare link_sif.
  `define declare_bsg_manycore_link_sif_s(addr_width_mp,data_width_mp,x_cord_width_mp,y_cord_width_mp) \
    `declare_bsg_manycore_fwd_link_sif_s(addr_width_mp,data_width_mp,x_cord_width_mp,y_cord_width_mp); \
    `declare_bsg_manycore_rev_link_sif_s(x_cord_width_mp,y_cord_width_mp,data_width_mp);               \
                                         \
    typedef struct packed {              \
      bsg_manycore_fwd_link_sif_s fwd;   \
      bsg_manycore_rev_link_sif_s rev;   \
    } bsg_manycore_link_sif_s

  // the W, E and ruche X link
  `define bsg_manycore_row_link_rev_width(x_cord_width_mp,y_cord_width_mp,data_width_mp) \
    (`bsg_manycore_return_packet_width(x_cord_width_mp,y_cord_width_mp,data_width_mp)-y_cord_width_mp)

  `define bsg_manycore_row_link_sif_width(addr_width_mp,data_width_mp,x_cord_width_mp,y_cord_width_mp) \
    ( `bsg_ready_and_link_sif_width(`bsg_manycore_link_fwd_width(addr_width_mp,data_width_mp,x_cord_width_mp,y_cord_width_mp)) \
    + `bsg_ready_and_link_sif_width(`bsg_manycore_row_link_rev_width(x_cord_width_mp,y_cord_width_mp,data_width_mp)))

  `define declare_bsg_manycore_row_link_sif_s(addr_width_mp,data_width_mp,x_cord_width_mp,y_cord_width_mp) \
    `declare_bsg_ready_and_link_sif_s(`bsg_manycore_link_fwd_width(addr_width_mp,data_width_mp,x_cord_width_mp,y_cord_width_mp),bsg_manycore_row_fwd_link_sif_s); \
    `declare_bsg_ready_and_link_sif_s(`bsg_manycore_row_link_rev_width(x_cord_width_mp,y_cord_width_mp,data_width_mp),bsg_manycore_row_rev_link_sif_s); \
                                           \
    typedef struct packed {                \
      bsg_manycore_row_fwd_link_sif_s fwd; \
      bsg_manycore_row_rev_link_sif_s rev; \
    } bsg_manycore_row_link_sif_s

  //  Convert between a request packet, {..., src_y_cord, src_x_cord, y_cord, x_cord},
  //  and the fwd data of a link. pkt and data must be signals (they go into $bits).
  //  A row link leaves out src_y_cord, a column link x_cord; unpacking puts my_cord
  //  (the receiving node's y or x) in its place.
  `define bsg_manycore_row_link_fwd_pack(pkt,x_cord_width_mp,y_cord_width_mp) \
    {pkt[$bits(pkt)-1:(2*x_cord_width_mp)+(2*y_cord_width_mp)], pkt[(2*x_cord_width_mp)+y_cord_width_mp-1:0]}

  `define bsg_manycore_row_link_fwd_unpack(data,my_cord,x_cord_width_mp,y_cord_width_mp) \
    {data[$bits(data)-1:(2*x_cord_width_mp)+y_cord_width_mp], my_cord, data[(2*x_cord_width_mp)+y_cord_width_mp-1:0]}

  `define bsg_manycore_col_link_fwd_pack(pkt,x_cord_width_mp,y_cord_width_mp) \
    pkt[$bits(pkt)-1:x_cord_width_mp]

  `define bsg_manycore_col_link_fwd_unpack(data,my_cord,x_cord_width_mp,y_cord_width_mp) \
    {data, my_cord}

  //  Convert between a response packet, {..., y_cord, x_cord}, and the rev data of a
  //  row link, which leaves out y_cord; unpacking puts my_y (the receiving node's y)
  //  in its place.
  `define bsg_manycore_row_link_rev_pack(pkt,x_cord_width_mp,y_cord_width_mp) \
    {pkt[$bits(pkt)-1:x_cord_width_mp+y_cord_width_mp], pkt[x_cord_width_mp-1:0]}

  `define bsg_manycore_row_link_rev_unpack(data,my_y,x_cord_width_mp,y_cord_width_mp) \
    {data[$bits(data)-1:x_cord_width_mp], my_y, data[x_cord_width_mp-1:0]}

`endif

