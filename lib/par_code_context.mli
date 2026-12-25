(* par_code_context.mli — Budgeted context injection (v0.4.0).
 *
 * Provides token estimation (CJK-aware heuristic) and conversation compaction
 * for long-session continuity. No external tokenizer dependency. *)

val text_token_estimate : string -> int
(** Estimate tokens: ASCII at 4 chars/token, non-ASCII codepoints at 2 tokens
    each (conservative for CJK). *)

val token_estimate : ?overhead_tokens:int -> Par.Types.conversation -> int
(** Estimate conversation tokens plus [overhead_tokens] (system prompt, tool
    schemas). Non-ASCII text is sized conservatively so compaction fires early
    rather than late. *)

val request_overhead_tokens :
  system_prompt:string -> tools:Par.Types.tool_descriptor list -> int
(** Estimate tokens spent on the system prompt and tool descriptors, which
    are resent with every request but are not part of the conversation. *)

val fallback_summary : Par.Types.conversation -> string
(** Compact summary used when compaction fires before any checkpoint exists:
    includes the original and latest user requests rather than only
    "Session in progress". *)

val compact :
  Par.Types.conversation ->
  budget_tokens:int ->
  ?overhead_tokens:int ->
  summary:string ->
  ?keep_recent:int ->
  unit ->
  Par.Types.conversation
(** When [token_estimate ~overhead_tokens conv > budget_tokens], replace older
    messages with [summary] while keeping the last [keep_recent] (default 8)
    messages verbatim. Returns [conv] unchanged if under budget or too few
    messages to compact. *)

val summary_message : string -> Par.Types.message
(** The system message used by [compact]; exported for tests. *)

val with_summary :
  Par.Types.conversation -> summary:string -> Par.Types.conversation
(** Append one summary message to the full conversation. *)

val merge_after_compaction :
  strict:bool ->
  full:Par.Types.conversation ->
  compacted:Par.Types.conversation ->
  returned:Par.Types.conversation ->
  Par.Types.conversation
(** Append the messages added after [compacted] to [full]. The compacted
    prefix is not copied, so the original history survives compaction.
    [strict] compares the prefix by shape (role, tool-call count, block
    count) rather than exact text: the engine decorates system messages with
    tool docs before a turn without changing the count. It still refuses a
    conversation that does not start with the compacted messages (for example
    a recovery path that hands back the full conversation). *)

val recovery_merge :
  load:(unit -> (Par.Types.conversation option, string) result) ->
  Par.Types.conversation ->
  (Par.Types.conversation -> Par.Types.conversation, string) result
(** Prepare the archive merge before continuing or restoring a checkpoint.
    An ordinary checkpoint needs no additional database read. *)
