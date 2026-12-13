(** Provider connection flows shared by `par connect` and the TUI. *)

val provider_choices : unit -> (int * Par_code_providers.preset) list

type choice = [ `Index of int | `Name of string ]

val parse_choice : count:int -> string -> choice
(** Number within [1..count] selects that entry; anything else is a name. *)

val run : ?ui:Par_code_ui.backend -> unit -> (unit, string) result
(** Interactive add/update of one provider: numbered picker, masked key, Enter
    defaults for base/model, save + activate. *)

val list : ?ui:Par_code_ui.backend -> unit -> unit
(** Print the active provider and every profile. *)

val use : ?ui:Par_code_ui.backend -> string -> (unit, string) result
val remove : ?ui:Par_code_ui.backend -> string -> (unit, string) result
