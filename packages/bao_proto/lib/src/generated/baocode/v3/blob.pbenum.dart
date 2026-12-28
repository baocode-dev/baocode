// This is a generated file - do not edit.
//
// Generated from baocode/v3/blob.proto.

// @dart = 3.3

// ignore_for_file: annotate_overrides, camel_case_types, comment_references
// ignore_for_file: constant_identifier_names
// ignore_for_file: curly_braces_in_flow_control_structures
// ignore_for_file: deprecated_member_use_from_same_package, library_prefixes
// ignore_for_file: non_constant_identifier_names, prefer_relative_imports

import 'dart:core' as $core;

import 'package:protobuf/protobuf.dart' as $pb;

/// BlobVariant selects the server-side representation served by BlobGet.
class BlobVariant extends $pb.ProtobufEnum {
  static const BlobVariant BLOB_VARIANT_UNSPECIFIED =
      BlobVariant._(0, _omitEnumNames ? '' : 'BLOB_VARIANT_UNSPECIFIED');

  /// Small thumbnail (e.g. <= 320px WebP/JPEG, ~15 KiB) for fast list/chat
  /// rendering before full image fetch.
  static const BlobVariant BLOB_VARIANT_THUMB =
      BlobVariant._(1, _omitEnumNames ? '' : 'BLOB_VARIANT_THUMB');

  /// Bounded preview excerpt (e.g. first/last 1 KiB of text output or first 20
  /// lines of a diff) for instant skeleton expansion.
  static const BlobVariant BLOB_VARIANT_PREVIEW =
      BlobVariant._(2, _omitEnumNames ? '' : 'BLOB_VARIANT_PREVIEW');

  /// Original byte-exact content matching BlobRef.sha256.
  static const BlobVariant BLOB_VARIANT_ORIG =
      BlobVariant._(3, _omitEnumNames ? '' : 'BLOB_VARIANT_ORIG');

  static const $core.List<BlobVariant> values = <BlobVariant>[
    BLOB_VARIANT_UNSPECIFIED,
    BLOB_VARIANT_THUMB,
    BLOB_VARIANT_PREVIEW,
    BLOB_VARIANT_ORIG,
  ];

  static final $core.List<BlobVariant?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 3);
  static BlobVariant? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const BlobVariant._(super.value, super.name);
}

/// BlobPool categorizes client-side CAS LRU eviction budgets.
class BlobPool extends $pb.ProtobufEnum {
  static const BlobPool BLOB_POOL_UNSPECIFIED =
      BlobPool._(0, _omitEnumNames ? '' : 'BLOB_POOL_UNSPECIFIED');

  /// Avatars, project icons, and thumbnails (e.g. 50 MiB LRU cap).
  static const BlobPool BLOB_POOL_THUMB_AND_ICON =
      BlobPool._(1, _omitEnumNames ? '' : 'BLOB_POOL_THUMB_AND_ICON');

  /// Chat images, expanded diffs, and large tool outputs (e.g. 150 MiB LRU cap).
  static const BlobPool BLOB_POOL_MEDIA_AND_OUTPUT =
      BlobPool._(2, _omitEnumNames ? '' : 'BLOB_POOL_MEDIA_AND_OUTPUT');

  /// User-initiated file downloads (managed separately from automatic LRU).
  static const BlobPool BLOB_POOL_DOWNLOAD =
      BlobPool._(3, _omitEnumNames ? '' : 'BLOB_POOL_DOWNLOAD');

  /// Remote server binaries and offline bundles (version-pruned, keep latest 3).
  static const BlobPool BLOB_POOL_SERVER_BINARY =
      BlobPool._(4, _omitEnumNames ? '' : 'BLOB_POOL_SERVER_BINARY');

  static const $core.List<BlobPool> values = <BlobPool>[
    BLOB_POOL_UNSPECIFIED,
    BLOB_POOL_THUMB_AND_ICON,
    BLOB_POOL_MEDIA_AND_OUTPUT,
    BLOB_POOL_DOWNLOAD,
    BLOB_POOL_SERVER_BINARY,
  ];

  static final $core.List<BlobPool?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 4);
  static BlobPool? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const BlobPool._(super.value, super.name);
}

/// BlobCompression specifies the outer-header encoding applied to the chunk
/// payload stream on STREAM_KIND_BLOB.
///
/// Wire framing invariant: individual chunk frames that follow the opening
/// header ALWAYS carry 6B frame header flags with
///   codec = COMPRESSION_CODEC_RAW (00), FRAME_FLAG_RAW_PAYLOAD = 1, dict_id = 0.
/// Compression or zstd_patch decoding is governed solely by this outer field so
/// chunks are never double-compressed.
class BlobCompression extends $pb.ProtobufEnum {
  static const BlobCompression BLOB_COMPRESSION_UNSPECIFIED = BlobCompression._(
      0, _omitEnumNames ? '' : 'BLOB_COMPRESSION_UNSPECIFIED');
  static const BlobCompression BLOB_COMPRESSION_RAW =
      BlobCompression._(1, _omitEnumNames ? '' : 'BLOB_COMPRESSION_RAW');
  static const BlobCompression BLOB_COMPRESSION_ZSTD =
      BlobCompression._(2, _omitEnumNames ? '' : 'BLOB_COMPRESSION_ZSTD');

  /// Cross-version delta generated with `zstd --patch-from <base_blob>`.
  /// Target integrity is always verified against the target SHA-256.
  static const BlobCompression BLOB_COMPRESSION_ZSTD_PATCH =
      BlobCompression._(3, _omitEnumNames ? '' : 'BLOB_COMPRESSION_ZSTD_PATCH');

  static const $core.List<BlobCompression> values = <BlobCompression>[
    BLOB_COMPRESSION_UNSPECIFIED,
    BLOB_COMPRESSION_RAW,
    BLOB_COMPRESSION_ZSTD,
    BLOB_COMPRESSION_ZSTD_PATCH,
  ];

  static final $core.List<BlobCompression?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 3);
  static BlobCompression? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const BlobCompression._(super.value, super.name);
}

/// RemoteServerCodec identifies compression used when streaming a remote server
/// binary archive (#1130 / #1732).
class RemoteServerCodec extends $pb.ProtobufEnum {
  static const RemoteServerCodec REMOTE_SERVER_CODEC_UNSPECIFIED =
      RemoteServerCodec._(
          0, _omitEnumNames ? '' : 'REMOTE_SERVER_CODEC_UNSPECIFIED');
  static const RemoteServerCodec REMOTE_SERVER_CODEC_ZST =
      RemoteServerCodec._(1, _omitEnumNames ? '' : 'REMOTE_SERVER_CODEC_ZST');
  static const RemoteServerCodec REMOTE_SERVER_CODEC_GZ =
      RemoteServerCodec._(2, _omitEnumNames ? '' : 'REMOTE_SERVER_CODEC_GZ');
  static const RemoteServerCodec REMOTE_SERVER_CODEC_ZST_PATCH =
      RemoteServerCodec._(
          3, _omitEnumNames ? '' : 'REMOTE_SERVER_CODEC_ZST_PATCH');

  static const $core.List<RemoteServerCodec> values = <RemoteServerCodec>[
    REMOTE_SERVER_CODEC_UNSPECIFIED,
    REMOTE_SERVER_CODEC_ZST,
    REMOTE_SERVER_CODEC_GZ,
    REMOTE_SERVER_CODEC_ZST_PATCH,
  ];

  static final $core.List<RemoteServerCodec?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 3);
  static RemoteServerCodec? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const RemoteServerCodec._(super.value, super.name);
}

const $core.bool _omitEnumNames =
    $core.bool.fromEnvironment('protobuf.omit_enum_names');
