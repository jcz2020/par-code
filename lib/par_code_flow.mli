(** v0.10.0 W2: workflows defined as files.

    A flow is [.par/flows/<id>.json] holding a PAR [workflow_def]. The SDK owns
    the engine (register / submit / status / cancel / recover); par-code owns the
    file convention and the slash command, so a flow can be reviewed, diffed and
    shared the way a skill can. *)

val dir : string
(** [".par/flows"] — where project definitions live, relative to the root. *)

val example_dir : string
(** ["examples/flows"] — definitions shipped with the repo. *)

val path_of : string -> string
(** [path_of id] is the project-local file backing flow [id]. *)

val def_of_string : string -> (Par.Types.workflow_def, string) result
(** Pure: parse one definition. Errors name the JSON or the schema problem
    rather than raising. *)

val load : string -> (Par.Types.workflow_def, string) result
(** Read [.par/flows/<id>.json], falling back to the shipped
    [examples/flows/<id>.json] so an example runs out of the box. A missing
    definition is an error naming both directories, not an empty one. *)

val builtin : string -> (Par.Types.workflow_def, string) result
(** A flow that ships inside the binary (currently [compose-seven]). Loading a
    file with the same id still wins. *)

val with_variable :
  Par.Types.workflow_def -> string -> string -> Par.Types.workflow_def
(** Replace one variable of a loaded definition. Used by [/flow run <id> <spec>]
    so a shipped flow can be pointed at the user's request. *)

val available : unit -> string list
(** Ids on disk — project first, then the shipped examples — sorted and
    de-duplicated. An absent directory contributes nothing. *)

type command =
  | List_flows
  | Run of { id : string; spec : string option }
  | Status of string option
  | Cancel of string
  | Approve of { id : string; approver : string }
  | Resume of string
  | Usage

val usage : string
val parse_command : string -> command
(** Pure parser for the text after [/flow]: run/status/cancel/approve/resume.
    Approver defaults to ["user"]; malformed arguments return [Usage]. *)

val check_approver :
  allowed_roles:string list option -> approver:string -> (string, string) result
(** Validate an approver against the checkpoint's allowed roles. [None] means
    no role restriction, an explicitly empty list rejects every approver. *)

val status_line : Par.Types.workflow_status -> string
(** One line for [workflow_status], including the elapsed time of a completed
    run and the failure category of a failed one. *)

val workflow_of : Par.Types.workflow_def -> Par.Types.workflow
(** Wrap a definition for [Runtime.submit_workflow]. *)

val interactive_agents : string list
(** Agent ids that can stop and wait for a human: [par] and [general] carry bash
    and write tools, [planner] asks whether to switch mode. *)

val agent_ids : Par.Types.workflow_def -> string list
(** Every [agent_id] a definition names, sorted. Pure: the definition is walked
    as JSON, so a new step shape needs no second visitor. *)
