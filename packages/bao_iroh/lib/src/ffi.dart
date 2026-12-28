/// The C interface of rust/src/lib.rs, built by hook/build.dart. Every
/// call returns at once; one that takes time answers through the callback
/// given to [biInit] (see iroh.dart).
@DefaultAsset('package:bao_iroh/src/ffi.dart')
library;

import 'dart:ffi';

/// The callback's `status`: done, failed, gone, a log line.
const biOk = 0, biErr = 1, biEnd = 2, biLog = 3;

typedef BiCallback = Void Function(
  Int64 req,
  Int32 status,
  Pointer<Uint8> data,
  Size len,
  Int64 value,
);

@Native<Int32 Function(Pointer<NativeFunction<BiCallback>>)>(
  symbol: 'bi_init',
  isLeaf: true,
)
external int biInit(Pointer<NativeFunction<BiCallback>> callback);

@Native<Void Function(Pointer<Uint8>, Size)>(symbol: 'bi_free', isLeaf: true)
external void biFree(Pointer<Uint8> data, int len);

@Native<Void Function(Int64)>(symbol: 'bi_release', isLeaf: true)
external void biRelease(int handle);

@Native<Void Function(Int64, Pointer<Uint8>, Pointer<Uint8>, Size)>(
  symbol: 'bi_endpoint_bind',
  isLeaf: true,
)
external void biEndpointBind(
  int req,
  Pointer<Uint8> secret,
  Pointer<Uint8> config,
  int len,
);

@Native<Void Function(Int64, Int64)>(symbol: 'bi_endpoint_info', isLeaf: true)
external void biEndpointInfo(int req, int handle);

@Native<Void Function(Int64, Int64, Int64)>(
  symbol: 'bi_endpoint_watch',
  isLeaf: true,
)
external void biEndpointWatch(int req, int handle, int seen);

@Native<Void Function(Int64, Int64)>(symbol: 'bi_endpoint_accept', isLeaf: true)
external void biEndpointAccept(int req, int handle);

@Native<Void Function(Int64, Int64, Pointer<Uint8>, Size)>(
  symbol: 'bi_endpoint_connect',
  isLeaf: true,
)
external void biEndpointConnect(
  int req,
  int handle,
  Pointer<Uint8> args,
  int len,
);

@Native<Void Function(Int64, Int64, Pointer<Uint8>, Size)>(
  symbol: 'bi_endpoint_connect_0rtt',
  isLeaf: true,
)
external void biEndpointConnect0Rtt(
  int req,
  int handle,
  Pointer<Uint8> args,
  int len,
);

@Native<Void Function(Int64)>(
  symbol: 'bi_endpoint_network_change',
  isLeaf: true,
)
external void biEndpointNetworkChange(int handle);

@Native<Void Function(Int64, Int64)>(
  symbol: 'bi_endpoint_force_network_change',
  isLeaf: true,
)
external void biEndpointForceNetworkChange(int req, int handle);

@Native<Void Function(Int64, Int64)>(symbol: 'bi_endpoint_close', isLeaf: true)
external void biEndpointClose(int req, int handle);

@Native<Void Function(Int64, Int64)>(symbol: 'bi_connection_open', isLeaf: true)
external void biConnectionOpen(int req, int handle);

@Native<Void Function(Int64, Int64)>(
  symbol: 'bi_connection_accept',
  isLeaf: true,
)
external void biConnectionAccept(int req, int handle);

@Native<Void Function(Int64, Int64)>(
  symbol: 'bi_connection_open_v3',
  isLeaf: true,
)
external void biConnectionOpenV3(int req, int handle);

@Native<Void Function(Int64, Int64)>(
  symbol: 'bi_connection_accept_v3',
  isLeaf: true,
)
external void biConnectionAcceptV3(int req, int handle);

@Native<Void Function(Int64, Int64)>(
  symbol: 'bi_connection_handshake_confirmed',
  isLeaf: true,
)
external void biConnectionHandshakeConfirmed(int req, int handle);

@Native<Int32 Function(Int64)>(
  symbol: 'bi_connection_is_early_data',
  isLeaf: true,
)
external int biConnectionIsEarlyData(int handle);

@Native<Void Function(Int64, Int64)>(symbol: 'bi_connection_info', isLeaf: true)
external void biConnectionInfo(int req, int handle);

@Native<Void Function(Int64, Int64)>(
  symbol: 'bi_connection_watch',
  isLeaf: true,
)
external void biConnectionWatch(int req, int handle);

@Native<Void Function(Int64, Int64)>(
  symbol: 'bi_connection_closed',
  isLeaf: true,
)
external void biConnectionClosed(int req, int handle);

@Native<Int32 Function(Int64, Int32)>(
  symbol: 'bi_connection_set_hold_open',
  isLeaf: true,
)
external int biConnectionSetHoldOpen(int handle, int enabled);

@Native<Void Function(Int64, Int64)>(
  symbol: 'bi_connection_open_raw',
  isLeaf: true,
)
external void biConnectionOpenRaw(int req, int handle);

@Native<Void Function(Int64, Int64)>(
  symbol: 'bi_connection_accept_raw',
  isLeaf: true,
)
external void biConnectionAcceptRaw(int req, int handle);

@Native<Void Function(Int64, Int64)>(
  symbol: 'bi_connection_stats',
  isLeaf: true,
)
external void biConnectionStats(int req, int handle);

@Native<Void Function(Int64)>(symbol: 'bi_frame_stats', isLeaf: true)
external void biFrameStats(int req);

@Native<Void Function(Int64, Uint32)>(
  symbol: 'bi_connection_close',
  isLeaf: true,
)
external void biConnectionClose(int handle, int code);

@Native<Int32 Function(Int64, Int32)>(
  symbol: 'bi_stream_set_priority',
  isLeaf: true,
)
external int biStreamSetPriority(int handle, int priority);

@Native<Void Function(Int64, Int64, Pointer<Uint8>, Size)>(
  symbol: 'bi_stream_send',
  isLeaf: true,
)
external void biStreamSend(int req, int handle, Pointer<Uint8> data, int len);

@Native<Void Function(Int64, Int64, Pointer<Uint8>, Size)>(
  symbol: 'bi_stream_send_raw',
  isLeaf: true,
)
external void biStreamSendRaw(
  int req,
  int handle,
  Pointer<Uint8> data,
  int len,
);

@Native<Void Function(Int64, Int64)>(symbol: 'bi_stream_recv', isLeaf: true)
external void biStreamRecv(int req, int handle);

@Native<Void Function(Int64, Int64)>(symbol: 'bi_stream_finish', isLeaf: true)
external void biStreamFinish(int req, int handle);

@Native<Void Function(Int64)>(symbol: 'bi_stream_reset', isLeaf: true)
external void biStreamReset(int handle);

@Native<Void Function(Int64, Int64, Pointer<Uint8>, Size, Uint8)>(
  symbol: 'bi_stream_v3_send',
  isLeaf: true,
)
external void biStreamV3Send(
  int req,
  int handle,
  Pointer<Uint8> data,
  int len,
  int extraFlags,
);

@Native<Void Function(Int64, Int64, Pointer<Uint8>, Size, Uint8)>(
  symbol: 'bi_stream_v3_send_raw',
  isLeaf: true,
)
external void biStreamV3SendRaw(
  int req,
  int handle,
  Pointer<Uint8> data,
  int len,
  int extraFlags,
);

@Native<Void Function(Int64, Int64)>(symbol: 'bi_stream_v3_recv', isLeaf: true)
external void biStreamV3Recv(int req, int handle);

@Native<Void Function(Int64, Int64, Pointer<Uint8>, Size)>(
  symbol: 'bi_raw_stream_write',
  isLeaf: true,
)
external void biRawStreamWrite(
  int req,
  int handle,
  Pointer<Uint8> data,
  int len,
);

@Native<Void Function(Int64, Int64, Size)>(
  symbol: 'bi_raw_stream_read',
  isLeaf: true,
)
external void biRawStreamRead(int req, int handle, int maxLen);

@Native<Void Function(Int64, Int64)>(
  symbol: 'bi_raw_stream_finish',
  isLeaf: true,
)
external void biRawStreamFinish(int req, int handle);

@Native<Void Function(Int64)>(symbol: 'bi_raw_stream_reset', isLeaf: true)
external void biRawStreamReset(int handle);
