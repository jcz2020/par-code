(** Human-readable rendering for PAR errors that reach ordinary users. *)

val quota_rejection_to_string : Par.Types.quota_rejection -> string

val error_to_string : Par.Types.error_category -> string
