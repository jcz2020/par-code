open Par

let quota_limit = function
  | Types.Max_tokens_per_turn -> Par_code_i18n.t "error.quota.per_turn"
  | Types.Max_total_tokens -> Par_code_i18n.t "error.quota.per_run"

let quota_scope = function
  | Types.Scope_runtime -> Par_code_i18n.t "error.quota.scope_run"
  | Types.Scope_agent { agent_id } ->
    Par_code_i18n.ts "error.quota.scope_agent" [ agent_id ]

let quota_rejection_to_string (rejection : Types.quota_rejection) =
  let values =
    [ quota_limit rejection.Types.limit_kind;
      string_of_int rejection.Types.limit;
      string_of_int rejection.Types.consumed;
      string_of_int rejection.Types.attempted;
      quota_scope rejection.Types.scope ]
  in
  match rejection.Types.phase with
  | Types.Before_request ->
    Par_code_i18n.ts "error.quota.before_request" values
  | Types.After_request ->
    Par_code_i18n.ts "error.quota.after_request" values

let error_to_string (error : Types.error_category) =
  match error with
  | Types.Timeout -> "Timeout"
  | Types.Invalid_input message ->
    Printf.sprintf "Invalid input: %s" message
  | Types.External_failure message ->
    Printf.sprintf "External failure: %s" message
  | Types.Rate_limited -> "Rate limited"
  | Types.Quota_exceeded rejection ->
    quota_rejection_to_string rejection
  | Types.Permission_denied message ->
    Printf.sprintf "Permission denied: %s" message
  | Types.Internal message -> Printf.sprintf "Internal error: %s" message
  | Types.Embedding_unsupported -> "Embedding unsupported"
  | Types.Cancelled Types.User_cancelled -> "Cancelled by user"
  | Types.Cancelled (Types.Guard_cancelled reason) ->
    Printf.sprintf "Cancelled by guard: %s" reason
