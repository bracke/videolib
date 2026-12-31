# Statuses and diagnostics

Statuses are the outcome of an operation; diagnostics explain it. Both are stable enumerations: consumers
localise from the value, and `Status_Image`/`Code_Image` give lower-case development strings for logs.

Every diagnostic has a severity (`information`, `warning`, `error`), an optional byte offset and a bounded
UTF-8 detail (160 bytes, cut at a character boundary). A list holds at most 32 diagnostics and counts the
ones it dropped. `check_all` verifies that every value below is listed here.

## Statuses

| Status | Meaning |
|---|---|
| `ok` | Success. |
| `end_of_stream` | No more data; stable on repetition. |
| `need_input` | More input is needed (live sources, or a decoder waiting for packets). |
| `need_output` | The output queue is full: receive frames, then repeat the call with the same input. |
| `would_block` | No progress is possible now (polling). |
| `unknown_format` | The bytes match no known container. |
| `unsupported_container` | A recognised container that is not supported. |
| `unsupported_codec` | A codec that is not supported in this container. |
| `unsupported_profile` | A supported codec in an unsupported profile, depth or chroma format. |
| `unsupported_feature` | A supported profile using an unsupported feature (interlacing, a coding tool). |
| `protected_content` | Encrypted or DRM-protected content. |
| `malformed` | The input violates its specification. |
| `truncated` | The input ends early. |
| `integrity_error` | A normative checksum does not match. |
| `over_limit` | A limit of the limit set was reached. |
| `out_of_memory` | An allocation failed. |
| `unreadable` | The file cannot be opened or read. |
| `io_error` | The source reported an error. |
| `not_seekable` | The source or container cannot seek there. |
| `timestamp_unavailable` | The operation needs timing the media does not have. |
| `invalid_argument` | An argument is out of its documented range. |
| `invalid_state` | The call is not allowed in the current state. |
| `cancelled` | The cancellation token was set. |
| `timed_out` | The deadline passed. |

## Diagnostic codes

| Code | Meaning |
|---|---|
| `no_diagnostic` | No condition (the default value of a record). |
| `generic_malformed` | The input violates its format in a way no specific code describes. |
| `generic_truncated` | The input ends inside a structure. |
| `generic_unsupported` | A feature outside the supported subset. |
| `generic_limit` | A geometry or size bound of the limit set was exceeded. |
| `out_of_memory_condition` | An allocation failed; the reservation was rolled back. |
| `cancelled_by_caller` | The cancellation token was set. |
| `deadline_passed` | The operation deadline passed. |
| `invalid_utf8_replaced` | Invalid UTF-8 in a text field was replaced by U+FFFD. |
| `field_truncated` | A text or metadata field was cut at Max_Metadata_Field. |
| `metadata_limit` | Total metadata reached Max_Metadata_Bytes; the rest was skipped. |
| `track_limit` | More tracks than Max_Tracks. |
| `index_limit` | An index reached Max_Index_Entries; further entries are not recorded. |
| `depth_limit` | Container nesting deeper than Max_Parse_Depth. |
| `packet_limit` | A packet larger than Max_Packet_Bytes. |
| `work_limit` | The work budget of the operation is exhausted. |
| `memory_limit` | The session memory budget is exhausted. |
| `source_open_failed` | The file could not be opened. |
| `source_read_failed` | The source reported a read error. |
| `source_seek_failed` | The source could not be positioned. |
| `source_short_read` | Fewer bytes than required were available. |
| `source_no_progress` | The source returned no bytes repeatedly. |
| `source_reentrant_use` | An adapter called back into its own source. |
| `source_busy` | The source was closed or reopened while leased. |
| `detect_need_more` | Too few bytes to decide the format. |
| `detect_recognised_unsupported` | The container was recognised but is not supported. |
| `y4m_bad_signature` | The stream does not start with "YUV4MPEG2 ". |
| `y4m_bad_parameter` | A header parameter is malformed (warning: an unknown parameter was ignored). |
| `y4m_missing_size` | W or H is missing or zero. |
| `y4m_unsupported_chroma` | A chroma mode outside the supported 8-bit subset. |
| `y4m_interlaced` | Interlaced header or frame. |
| `y4m_bad_frame_header` | A frame does not start with a FRAME line. |
| `y4m_truncated_frame` | The stream ends inside a frame payload. |
| `y4m_missing_rate` | No frame rate: timestamps are unknown (warning). |
| `raw_size_mismatch` | A raw packet is not exactly one stored frame. |
| `raw_unsupported_layout` | A raw track whose layout cannot be represented. |
| `avi_bad_chunk` | A RIFF chunk header is invalid. |
| `avi_chunk_overflow` | A chunk extends beyond its parent. |
| `avi_missing_header` | A required header list or chunk is missing. |
| `avi_bad_stream_header` | A stream header is invalid. |
| `avi_bad_format` | A stream format chunk is invalid. |
| `avi_index_invalid` | An index entry points outside the movie data. |
| `avi_index_cycle` | Index references form a cycle. |
| `avi_index_fallback_scan` | The index was unusable; a bounded scan was used (warning). |
| `avi_unsupported_index` | An index type outside the supported subset. |
| `avi_field_pair_unsupported` | Field-pair MJPEG frames. |
| `avi_unknown_stream` | A stream of an unknown type was ignored (warning). |
| `jpeg_decode_failed` | jpeglib reported a decoding failure. |
| `jpeg_missing_huffman_tables` | An MJPEG frame lacks Huffman tables outside the documented convention. |
| `jpeg_unsupported_variant` | A JPEG process jpeglib does not support. |
| `jpeg_geometry_changed` | An MJPEG frame differs in size from the track. |
| `gif_decode_failed` | giflib reported a decoding failure. |
| `gif_zero_delay` | A frame delay of zero (reported, not altered). |
| `gif_bad_block` | A GIF block is invalid or exceeds the stream. |
| `gif_plain_text_not_rendered` | A plain text extension was not rendered (warning). |
| `gif_zero_duration_loop` | Repetition is signalled but the animation has no duration (warning). |
| `ebml_bad_vint` | An EBML variable-size integer is invalid. |
| `ebml_bad_size` | An element size is invalid or exceeds its parent; as a warning, a float element that is not finite (ignored). |
| `ebml_unknown_size_not_allowed` | Unknown size on an element that must be sized. |
| `ebml_bad_header` | The EBML header is invalid. |
| `ebml_nesting` | Elements are nested illegally. |
| `ebml_unsupported_version` | An EBML or DocType version outside the supported range. |
| `ebml_crc_mismatch` | A CRC-32 element does not match its parent's data. |
| `mkv_bad_block` | A block or simple block is invalid. |
| `mkv_bad_lacing` | Lace sizes are inconsistent. |
| `mkv_missing_tracks` | No Tracks element. |
| `mkv_bad_track` | A track entry is invalid. |
| `mkv_content_encoding_unsupported` | Content compression outside the supported subset. |
| `mkv_encrypted` | Content encryption (protected content). |
| `mkv_cue_invalid` | A cue point is invalid and was ignored. |
| `mkv_webm_violation` | A WebM file uses an element or codec WebM does not allow. |
| `mkv_unknown_codec` | A codec ID without a mapping. |
| `mkv_bad_timestamp` | A timestamp is out of range. |
| `mkv_seek_invalid` | A SeekHead entry is invalid, repeated or cyclic and was ignored. |
| `mp4_bad_box` | A box header is invalid. |
| `mp4_box_overflow` | A box extends beyond its parent. |
| `mp4_missing_moov` | No movie box. |
| `mp4_bad_sample_table` | Sample tables are inconsistent. |
| `mp4_sample_outside_mdat` | A sample lies outside the file. |
| `mp4_external_reference` | A data reference to another file (not followed). |
| `mp4_protected` | An encrypted sample entry. |
| `mp4_unsupported_edit` | An edit list outside the supported subset. |
| `mp4_fragmented` | A movie fragment feature outside the supported subset (undefined flags or versions, data before its moof on a forward-only source). |
| `mp4_bad_fragment` | A movie fragment is invalid. |
| `mp4_unsupported_sample_entry` | A sample entry outside the supported subset. |
| `mp4_bad_matrix` | A transformation matrix other than the supported orientations. |
| `mp4_bad_segment_index` | A segment index (sidx) disagrees with the fragments it indexes (warning; it is not used). |
| `ivf_bad_header` | The IVF file header is invalid. |
| `ivf_bad_frame` | An IVF frame header is invalid. |
| `mpeg_sync_lost` | Bytes between the packets of a transport or program stream were skipped (warning). |
| `mpeg_bad_table` | A program table is damaged or says what is not supported (warning). |
| `mpeg_bad_packet` | A packet header is invalid; the packet was dropped (warning). |
| `mpeg_packets_lost` | Transport packets are missing; the track goes on at its next access point (warning). |
| `mpeg_scrambled` | Scrambled packets were dropped (warning). |
| `mpeg_bad_unit` | Data that is no picture or sound frame, or is of another form than before (warning). |
| `mpeg_streams_changed` | The streams of a program changed (information). |
| `mpeg_clock_jump` | The clock of a program jumped; the times go on without a gap (information). |
| `ogg_sync_lost` | Bytes between Ogg pages were skipped, or a page with a wrong checksum (warning). |
| `ogg_bad_packet` | A packet of an Ogg stream was lost with part of its pages (warning). |
| `ogg_stream_ignored` | A stream of a chained Ogg file fits none of the tracks (warning). |
| `flv_bad_header` | The header of a Flash video file is damaged (warning). |
| `flv_bad_tag` | A tag of a Flash video file is damaged; it is left out (warning). |
| `flv_sync_lost` | Bytes between the tags of a Flash video file were skipped (warning). |
| `flv_truncated` | The last tag of a Flash video file is cut short (warning). |
| `flv_bad_script` | The metadata of a Flash video file are damaged (warning). |
| `flv_track_ignored` | A Flash video file changes to another codec, or has a track that begins late (warning). |
| `rcv_bad_header` | The header of an RCV file is damaged. |
| `asf_bad_header` | The header of an ASF file is damaged. |
| `asf_bad_object` | An object of an ASF file is damaged; it is left out (warning). |
| `asf_bad_packet` | A data packet of an ASF file is damaged, or a part of a media object is missing (warning). |
| `asf_truncated` | An ASF file ends inside a data packet (warning). |
| `asf_protected` | An ASF file is protected by digital rights management. |
| `mxf_bad_partition` | A partition of an MXF file is damaged. |
| `mxf_bad_metadata` | The header metadata of an MXF file are damaged or missing. |
| `mxf_bad_index` | An index table segment of an MXF file is damaged and left out, or pictures of many sizes in one piece have no index and can't be told apart. |
| `mxf_bad_element` | Pictures or sound in an MXF file are damaged or lie outside any track (warning); reading goes on after them. |
| `mxf_truncated` | An MXF file ends inside a triplet (warning). |
| `mxf_protected` | Pictures or sound in an MXF file are encrypted; the track is refused. |
| `mxf_external_essence` | The pictures or sound that an MXF file describes are in other files, which aren't opened. |
| `mxf_edits_ignored` | An MXF file shows several parts of a track, or another order; all is played as stored (warning). |
| `codec_bad_configuration` | Codec configuration (private data, sequence header) is invalid. |
| `codec_bad_bitstream` | The bitstream violates its specification. |
| `codec_missing_reference` | A frame needs a reference that is not available. |
| `codec_unsupported_tool` | A coding tool outside the supported subset. |
| `codec_checksum_mismatch` | A normative checksum does not match. |
| `codec_dimension_change` | The coded size changed. |
| `codec_format_changed` | The output format changed (Receive reports it). |
| `codec_card_not_used` | The graphics card was asked for and is not used; the text says why. |
| `encode_unsupported` | The codec cannot hold such pictures, or not without losing what the caller did not agree to lose (alpha); the encoder is not configured. |
| `encode_not_like` | A picture given to an encoder differs from the one it was configured with in size, pixel format or colours; it is not taken. |
| `encode_time` | A picture has no time and no frame rate was given, or its time is not after that of the picture before; it is not taken. |
| `encode_left_out` | A GIF picture was left out: it would be shown for less than two hundredths of a second (warning). |
| `encode_failed` | A picture could not be encoded. |
| `codec_card_lost` | The graphics card failed; decoding goes on by the processor at the next starting point, encoding with a new key picture; both stop if the card is required. |
| `time_overflow` | A timestamp does not fit after conversion. |
| `time_conflict` | Container and codec timing disagree. |
| `seek_no_sync_point` | No sync point on the requested side of the target. |
| `seek_index_built` | A seek index was built by scanning (information). |
| `seek_position_unknown` | The position after a seek is not known. |
| `colour_assumed` | Colour metadata was missing; the documented fallback was assumed. |
| `colour_unsupported` | A matrix, transfer or primaries value outside the supported conversions. |
| `colour_conflict` | Container and codec colour metadata disagree. |
| `render_unsupported_orientation` | A transformation other than the supported orientations. |
| `render_interlaced` | An interlaced picture was refused, or rendered as interleaved fields on request. |
| `render_hdr` | A picture with an HDR transfer was tone mapped to standard range (information), rendered without that on request (warning), or refused on request (error). |
| `render_primaries_kept` | Primaries other than BT.709 were kept: no gamut conversion was applied. |
| `render_bad_request` | Render options, a frame layout or a target buffer are invalid. |
| `playback_audio_not_decoded` | Audio is present but not decoded (video-only playback). |
| `playback_clock_fallback` | Timing was unavailable; the caller rate is used. |
| `playback_frame_dropped` | A late frame was dropped by the opt-in policy. |
| `subtitle_bad_cue` | A subtitle cue is malformed (timing, end not after start, UTF-8, missing duration); the input was refused, or the cue skipped under `Skip_Cue`. |
| `subtitle_markup_removed` | Markup was removed from cue text. |
| `subtitle_unsupported` | A subtitle format outside the supported subset. |
| `subtitle_missing_font` | No font has a character of the text that was drawn (warning). |
