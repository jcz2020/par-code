(** Self-update logic for [par upgrade].
    eio-based HTTP; atomic replace with smoke-test + rollback. *)

(** Return the current version string. *)
val current_version : unit -> string

val resolve_bin_path : executable:string -> string
(** Resolve a possibly relative symlink one level. *)

val running_bin_dir : unit -> string
(** Directory of the running executable after symlink resolution; uninstall
    and update must agree on this directory. *)

val normalize_target : string -> string
(** Accept [--to 0.18.13] as well as [--to v0.18.13]. *)

val verify_sha256 : expected:string -> string -> bool
(** Verify a SHA-256 hex digest against [data]; used by prebuilt and source
    downloads. *)

(** [is_newer ~latest ~current] is true only when [latest] is strictly newer,
    comparing dotted numbers and ignoring a pre-release suffix. *)
val is_newer : latest:string -> current:string -> bool

(** What an upgrade request should do. Decided without the network so the
    guard rails are testable. [Current_is_ahead] means the running version is
    newer than the release (local build or yanked tag) and must not be
    replaced. *)
type decision =
  | Already_current
  | Current_is_ahead
  | Newer_available of string
  | Downgrade of string

(** [decide_upgrade ~current ~resolved ~explicit] classifies an upgrade to
    [resolved]. [explicit] is true when the user named the version with
    [--to]; only then can a downgrade proceed. *)
val decide_upgrade :
  current:string -> resolved:string -> explicit:bool -> decision

(** Fetch the latest release tag from GitHub.
    Honors [PAR_MIRROR] and [PAR_NO_UPDATE_CHECK] (cache-only offline mode).
    The 24h cache is only used when [force] is false; an explicit update or
    check passes [~force:true] so a fresh cache cannot hide a new release.
    Default timeout 2.0s.
    Never call this on the startup path: it touches the network. *)
val fetch_latest_tag :
  ?force:bool -> ?timeout:float -> unit ->
  (string, [> `Http of string | `Offline ]) result

(** v0.18.11 (#48): what [--check] prints and its exit code, from one
    comparison. [1] means a newer release exists; older/equal is [0] and never
    calls an older remote tag "latest". *)
val check_report : current:string -> latest:string -> string list * int

(** Every file the installer owns in [bin_dir]: [par] plus the bundled
    libsqlite3/libgmp libraries. Uninstall removes exactly this list. *)
val installed_files : bin_dir:string -> string list

(** The payload of an extracted release archive: the [par] binary and the
    bundled libraries that sit beside it. [None] when the archive has no
    binary. *)
val package_files : staging:string -> (string * string list) option

(** Install [(src, dst)] pairs as one transaction: back up every destination,
    move the new files in, run [smoke], and restore the old set completely on
    any failure. Exposed so a fixture can prove the rollback without Eio. *)
val install_files_core :
  files:(string * string) list ->
  smoke:(unit -> (unit, string) result) ->
  (unit, [> `Rename_failed of string | `Smoke_test_failed of string ]) result

(** Cache-only view for startup (no network).
    [Some tag] when the cached release tag is newer than [current]. *)
val cached_update_notice : current:string -> string option

(** True when the release cache is missing or older than its 24h TTL. *)
val cache_needs_refresh : unit -> bool

(** PAR SDK requirement declared in a [dune-project], e.g.
    [Some "0.18.2-beta.20261212"] for [`(par (>= 0.18.2-beta.20261212))`].
    The source-upgrade path pins exactly this version. *)
val par_requirement : string -> string option

val platform_for_uname :
  string ->
  string ->
  (string * string, [> `Download_failed of string ]) result
(** Map [uname -s] / [uname -m] to a release platform id and archive suffix. *)

(** Download, verify, and install a new version.
    [~target] overrides the version to install (default: latest).
    Progress lines go to stderr, one per phase.
    Prebuilt platforms download the release asset; platforms without one
    (or with [PAR_UPGRADE_FORCE_SOURCE=1]) build the tag's source archive
    with the user's opam switch. Returns [\`Upgraded tag] when a new binary
    was installed and [\`Up_to_date version] when nothing was replaced. *)
val perform_upgrade :
  ?target:string -> unit ->
  ( [> `Upgraded of string | `Up_to_date of string ],
    [> `Download_failed of string | `Checksum_mismatch
     | `Smoke_test_failed of string | `Rename_failed of string
     | `Source_build_failed of string ] )
  result

(** Version reported by a [par --version] banner, e.g. ["0.18.1"] for
    ["par 0.18.1"]. [None] when the output is not a par banner. *)
val banner_version : string -> string option

(** Atomically replace [dst] with [src] using [rename(2)].
    Post-swap smoke test: runs [{dst} --version] with 3s timeout.
    With [~expected], the reported version must match it exactly.
    Rolls back on failure. *)
val atomic_replace :
  expected:string option -> src:string -> dst:string ->
  (unit, [> `Rename_failed of string ]) result
