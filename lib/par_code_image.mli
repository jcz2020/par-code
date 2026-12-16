(** Bounded image attachments for one multimodal user turn. *)

type t = {
  filename : string;
  media_type : string;
  bytes : int;
  block : Par.Types.content_block;
}

val max_file_bytes : int
(** 5 MiB per image. *)

val max_turn_bytes : int
(** 10 MiB of source image bytes per user turn. *)

val load :
  ?protected_prefixes:string list ->
  string ->
  (t, string) result
(** Resolve a quoted path or [file://] URI, reject symlinks and protected
    prefixes, validate PNG/JPEG/WebP magic bytes, enforce the 5 MiB limit, and
    build a PAR [Image_block]. *)

val total_bytes : t list -> int

val append_checked :
  t list ->
  t ->
  (t list, string) result
(** Append while enforcing {!max_turn_bytes}. *)

val label : t -> string
(** Transcript/history placeholder: [[image filename]]. *)

val content_blocks :
  text:string ->
  t list ->
  Par.Types.content_block list
(** User text followed by image blocks, ready for
    [Runtime.invoke_content]. *)

val extract_file_uris :
  ?protected_prefixes:string list ->
  string ->
  string * t list * string list
(** Remove lines that are image [file://] drop/paste tokens, returning the
    remaining text, loaded images, and any load warnings. Non-image URIs stay
    untouched. *)

val sanitize_conversation :
  images:t list ->
  Par.Types.conversation ->
  Par.Types.conversation
(** Replace embedded image payloads with text placeholders before persistence. *)

val is_vision_error : string -> bool
(** True when a provider error is likely caused by unsupported image input, so
    the TUI can restore the text draft without silently dropping the task. *)
