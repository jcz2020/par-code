(* par_code_context.mli — Budgeted context injection (v0.4.0).
 *
 * Provides token estimation (chars/4 heuristic) and conversation compaction
 * for long-session continuity. No external tokenizer dependency. *)

val token_estimate : Par.Types.conversation -> int
(** Estimate token count using chars/4 heuristic. Conservative (over-estimates)
    so compaction fires early rather than late. *)

val compact :
  Par.Types.conversation ->
  budget_tokens:int ->
  summary:string ->
  ?keep_recent:int ->
  unit ->
  Par.Types.conversation
(** When [token_estimate conv > budget_tokens], replace older messages with
    [summary] while keeping the last [keep_recent] (default 8) messages verbatim.
    Returns [conv] unchanged if under budget or too few messages to compact. *)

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
