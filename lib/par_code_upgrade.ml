let (let*) = Result.bind

let current_version () = Par_code_version.version

(** Resolve a possibly relative symlink one level; relative targets are
    joined to the symlink's own directory, not the caller's cwd. *)
let resolve_bin_path ~(executable : string) : string =
  let abs =
    if Filename.is_relative executable then
      Filename.concat (Sys.getcwd ()) executable
    else executable
  in
  let target = try Unix.readlink abs with _ -> abs in
  let resolved =
    if Filename.is_relative target then
      Filename.concat (Filename.dirname abs) target
    else target
  in
  (* Canonicalize ".." and any symlink chain. A missing target is not an
     error here; callers only need a best-effort path. *)
  try Unix.realpath resolved with _ -> resolved

let normalize_target (t : string) : string =
  if String.length t > 0 && t.[0] = 'v' then t else "v" ^ t

let executable_path () =
  (* On Linux /proc/self/exe is the real binary even when the process was
     started through PATH or a symlink. macOS has no /proc; resolve argv[0]
     through PATH (or cwd for a relative path with a slash) instead. *)
  try Unix.readlink "/proc/self/exe"
  with _ ->
    let name = Sys.executable_name in
    if not (Filename.is_relative name) then name
    else if String.contains name '/' then Filename.concat (Sys.getcwd ()) name
    else
      let path = Option.value (Sys.getenv_opt "PATH") ~default:"" in
      let dirs = String.split_on_char ':' path in
      match
        List.find_map
          (fun dir ->
             let candidate = Filename.concat dir name in
             if Sys.file_exists candidate then Some candidate else None)
          dirs
      with
      | Some candidate -> candidate
      | None -> name

let running_bin_dir () =
  Filename.dirname (resolve_bin_path ~executable:(executable_path ()))

(* v0.15.1: the update notice compared for inequality, so a stale cached tag
   (or any older release) printed "is available" while the running version was
   already newer. Compare numerically instead. *)
let version_components (s : string) : int list =
  let s = String.trim s in
  let s = if s <> "" && s.[0] = 'v' then String.sub s 1 (String.length s - 1) else s in
  let s = match String.index_opt s '-' with Some i -> String.sub s 0 i | None -> s in
  String.split_on_char '.' s |> List.filter_map int_of_string_opt

let is_newer ~(latest : string) ~(current : string) : bool =
  let rec cmp a b =
    match a, b with
    | x :: xs, y :: ys -> if x <> y then compare x y else cmp xs ys
    | x :: _, [] -> compare x 0
    | [], y :: _ -> compare 0 y
    | [], [] -> 0
  in
  cmp (version_components latest) (version_components current) > 0

let cache_path () =
  Filename.concat (Par_code_config.config_dir ()) ".latest-cache.json"

let cache_ttl = 24.0 *. 60.0 *. 60.0

type cache_entry = {
  last_checked : float;
  latest_tag : string;
  etag : string option;
}

let read_cache () =
  try
    let path = cache_path () in
    if not (Sys.file_exists path) then None
    else
      let ic = open_in path in
      let s = really_input_string ic (in_channel_length ic) in
      close_in ic;
      let json = Yojson.Safe.from_string s in
      let open Yojson.Safe.Util in
      Some {
        last_checked = json |> member "last_checked" |> to_float;
        latest_tag = json |> member "latest_tag" |> to_string;
        etag = (match json |> member "etag" with `String e -> Some e | _ -> None);
      }
  with _ -> None

let write_cache entry =
  try
    let json = `Assoc [
      ("last_checked", `Float entry.last_checked);
      ("latest_tag", `String entry.latest_tag);
      ("etag", match entry.etag with Some s -> `String s | None -> `Null);
    ] in
    let oc = open_out (cache_path ()) in
    output_string oc (Yojson.Safe.pretty_to_string ~std:true json);
    output_char oc '\n';
    close_out oc
  with _ -> ()

(* Startup must never wait on GitHub: it only reads the cache. A stale or
   missing cache asks for a refresh, which [main.ml] runs in a detached child
   so the first frame is not delayed. *)
let cached_update_notice ~(current : string) : string option =
  match read_cache () with
  | Some c when is_newer ~latest:c.latest_tag ~current -> Some c.latest_tag
  | _ -> None

let cache_needs_refresh () =
  match read_cache () with
  | None -> true
  | Some c -> Unix.gettimeofday () -. c.last_checked >= cache_ttl

let github_host () =
  Option.value ~default:"api.github.com" (Sys.getenv_opt "PAR_MIRROR")

let download_host () =
  Option.value ~default:"github.com" (Sys.getenv_opt "PAR_MIRROR")

let user_agent = "par-code/" ^ Par_code_version.version

let tls_wrapper uri raw_flow =
  let cfg = Lazy.force Par.Http_client.tls_config in
  (* PAR 0.16 dropped [Http_client.tls_host_of_string]; [tls-eio]'s [~host]
     takes a [Domain_name.t], so build it here. An unparsable host keeps the
     SNI-less path rather than silently skipping certificate checks. *)
  match Uri.host uri with
  | None -> Tls_eio.client_of_flow cfg raw_flow
  | Some host ->
    (match Domain_name.of_string host with
     | Ok d ->
       (match Domain_name.host d with
        | Ok h -> Tls_eio.client_of_flow cfg ~host:h raw_flow
        | Error _ -> Tls_eio.client_of_flow cfg raw_flow)
     | Error _ -> Tls_eio.client_of_flow cfg raw_flow)

let make_client net = Cohttp_eio.Client.make ~https:(Some tls_wrapper) net

(* [on_start] receives the advertised Content-Length (when the server sent
   one) and [on_chunk] the running byte count, so a multi-megabyte download
   can report progress instead of looking frozen. Both default to no-ops. *)
let max_body_bytes = 100 * 1024 * 1024

(* Every read and the initial request are bounded: a TCP connection that is
   accepted but never answered used to hang [par upgrade] forever. [idle] is
   the gap allowed between chunks, so a big download on a slow link is fine
   while a dead one fails in seconds. *)
let with_read_timeout ?clock ~idle f =
  match clock with
  | None -> f ()
  | Some clock ->
    (try Eio.Time.with_timeout_exn clock idle f with
     | Eio.Time.Timeout ->
       failwith (Printf.sprintf "no data for %.0fs (connection stalled)" idle))

let http_get
    ?(on_start = fun _ -> ())
    ?(on_chunk = fun ~total:_ ~length:_ -> ())
    ?clock
    ?(connect_timeout = 20.0)
    ?(idle_timeout = 60.0)
    ~net ~sw ~headers url =
  let read_body ~length resp_body =
    on_start length;
    let buf = Buffer.create 65536 in
    let chunk = Cstruct.create 65536 in
    let total = ref 0 in
    let rec loop () =
      match with_read_timeout ?clock ~idle:idle_timeout
              (fun () -> Eio.Flow.single_read resp_body chunk) with
      | 0 -> ()
      | n ->
        total := !total + n;
        if !total > max_body_bytes then
          failwith (Printf.sprintf "response larger than %d bytes" max_body_bytes);
        Buffer.add_string buf (Cstruct.to_string (Cstruct.sub chunk 0 n));
        on_chunk ~total:!total ~length;
        loop ()
      | exception End_of_file -> ()
    in
    loop ();
    Buffer.contents buf
  in
  let rec follow redirects_left url =
    let uri = Uri.of_string url in
    let client = make_client net in
    let hdrs = Cohttp.Header.of_list headers in
    let resp, resp_body =
      match with_read_timeout ?clock ~idle:connect_timeout
              (fun () -> Cohttp_eio.Client.call ~sw ~headers:hdrs client `GET uri) with
      | r -> r
      | exception Failure m -> failwith ("connect: " ^ m) in
    let status = Cohttp.Code.code_of_status (Http.Response.status resp) in
    let resp_headers = Http.Response.headers resp in
    let etag = Cohttp.Header.get resp_headers "etag" in
    let content_length =
      match Cohttp.Header.get resp_headers "content-length" with
      | Some s -> int_of_string_opt (String.trim s)
      | None -> None in
    match status, redirects_left with
    | (301 | 302 | 303 | 307 | 308), n when n > 0 ->
      (match Cohttp.Header.get resp_headers "location" with
       | Some location -> follow (n - 1) location
       | None ->
         let body = read_body ~length:content_length resp_body in
         (status, etag, content_length, body))
    | _ ->
      let body = read_body ~length:content_length resp_body in
      (status, etag, content_length, body)
  in
  follow 5 url

let fetch_latest_tag_core ~net ~sw ~clock ?(force = false) ?(timeout=2.0) () =
  let now = Unix.gettimeofday () in
  if Sys.getenv_opt "PAR_NO_UPDATE_CHECK" = Some "1"
  || Sys.getenv_opt "PAR_NO_UPDATE_CHECK" = Some "true" then
    match read_cache () with
    | Some c -> Ok c.latest_tag
    | None -> Error `Offline
  else
    let cached = read_cache () in
    (* v0.18.11 (#48): the 24h TTL belongs to the startup hint. An explicit
       [par update] / [--check] must ask the remote, or a release published
       minutes ago stays invisible for a day. *)
    match cached with
    | Some c when (not force) && now -. c.last_checked < cache_ttl ->
      Ok c.latest_tag
    | _ ->
      let base = [
        ("User-Agent", user_agent);
        ("Accept", "application/vnd.github.v3+json");
      ] in
      let headers = match cached with
        | Some { etag = Some e; _ } -> ("If-None-Match", e) :: base
        | _ -> base in
      let url = Printf.sprintf "https://%s/repos/jcz2020/par-code/releases/latest"
        (github_host ()) in
      (try
        let (status, etag, _, body) =
          try
            Eio.Time.with_timeout_exn clock timeout (fun () ->
                http_get ~clock ~connect_timeout:timeout ~idle_timeout:timeout
                  ~net ~sw ~headers url)
          with Eio.Time.Timeout ->
            failwith (Printf.sprintf "timed out after %.0fs" timeout) in
        if status = 304 then
          match cached with
          | Some c ->
            write_cache { c with last_checked = now }; Ok c.latest_tag
          | None -> Error (`Http "304 without cache")
        else if status = 200 then begin
          let json = Yojson.Safe.from_string body in
          let tag = Yojson.Safe.Util.(json |> member "tag_name" |> to_string) in
          write_cache { last_checked = now; latest_tag = tag; etag };
          Ok tag
        end else
          Error (`Http (Printf.sprintf "HTTP %d" status))
      with
      | Eio.Io _ -> Error `Offline
      | Failure m -> Error (`Http m)
      | exn -> Error (`Http (Printexc.to_string exn)))

(* v0.18.11 (#48): one place decides what [--check] says, so the printed tag
   and the exit code can never contradict each other. *)
let check_report ~(current : string) ~(latest : string) : string list * int =
  if is_newer ~latest ~current then
    ([ Printf.sprintf "latest:  %s" latest; "update available" ], 1)
  else if is_newer ~latest:current ~current:latest then
    ([ Printf.sprintf "remote:  %s" latest;
       "installed is newer - nothing to update" ], 0)
  else
    ([ Printf.sprintf "latest:  %s" latest; "up to date" ], 0)

(* A successful install makes the tag the cache's latest, so the next startup
   hint or offline check cannot fall back to an older one. *)
let record_latest_tag (tag : string) =
  write_cache { last_checked = Unix.gettimeofday (); latest_tag = tag; etag = None }

let fetch_latest_tag ?force ?timeout () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let clock = Eio.Stdenv.clock env in
  fetch_latest_tag_core ~net ~sw ~clock ?force ?timeout ()

let platform_for_uname os arch =
  match (String.lowercase_ascii os, String.lowercase_ascii arch) with
  | ("linux", "x86_64") -> Ok ("linux-x64", "tar.gz")
  | ("linux", "aarch64") | ("linux", "arm64") -> Ok ("linux-arm64", "tar.gz")
  | ("darwin", "arm64") | ("darwin", "aarch64") -> Ok ("darwin-arm64", "zip")
  | ("darwin", "x86_64") | ("darwin", "amd64") -> Ok ("darwin-x64", "zip")
  | (os, arch) ->
    Error (`Download_failed (Printf.sprintf "Unsupported platform: %s/%s" os arch))

let detect_platform () =
  let uname_flag =
    try
      let ic = Unix.open_process_in "uname -s" in
      let s = input_line ic in
      ignore (Unix.close_process_in ic);
      s
    with _ -> Sys.os_type in
  let arch_str =
    try
      let ic = Unix.open_process_in "uname -m" in
      let s = input_line ic in
      ignore (Unix.close_process_in ic);
      s
    with _ -> "unknown" in
  platform_for_uname uname_flag arch_str

let verify_sha256 ~expected data =
  (* Releases may publish either a bare hash or `sha256sum` output
     (`<hash>  <filename>`); compare the first field in both cases. *)
  let expected =
    match String.split_on_char ' ' (String.trim expected) with
    | x :: _ -> x
    | [] -> ""
  in
  let computed = Digestif.SHA256.digest_string data |> Digestif.SHA256.to_hex in
  String.lowercase_ascii computed = String.lowercase_ascii expected

let rec rm_rf path =
  if Sys.file_exists path then
    if Sys.is_directory path then begin
      Array.iter (fun e -> rm_rf (Filename.concat path e)) (Sys.readdir path);
      Unix.rmdir path
    end else
      Sys.remove path

let find_par_in dir =
  let found = ref None in
  let rec walk d =
    if Sys.is_directory d then
      Array.iter (fun e ->
        let p = Filename.concat d e in
        if e = "par" && not (Sys.is_directory p) then found := Some p
        else if Sys.is_directory p then walk p
      ) (Sys.readdir d)
  in
  walk dir; !found

let banner_version output =
  let line = match String.split_on_char '\n' (String.trim output) with
    | first :: _ -> String.trim first
    | [] -> "" in
  match String.split_on_char ' ' line with
  | "par" :: version :: _ when version <> "" -> Some version
  | _ -> None

(* v0.18.11 (#47): a release is more than the par binary. The archive ships
   libsqlite3/libgmp and the sqlite-vec extension beside it; replacing only
   [par] leaves the old shared libraries or extension loading under a new
   binary. *)
let bundled_lib_prefixes = [ "libsqlite3"; "libgmp"; "vec0" ]

let is_bundled_lib name =
  let name = String.lowercase_ascii name in
  List.exists (fun p -> String.starts_with ~prefix:p name) bundled_lib_prefixes

let bundled_libs_in dir =
  if not (Sys.file_exists dir) then []
  else
    Sys.readdir dir |> Array.to_list
    |> List.filter (fun e ->
        is_bundled_lib e && not (Sys.is_directory (Filename.concat dir e)))
    |> List.map (Filename.concat dir)
    |> List.sort compare

(* Every file the installer owns in [bin_dir]. Uninstall removes exactly these
   and keeps config/db. *)
let installed_files ~bin_dir =
  let par = Filename.concat bin_dir "par" in
  (if Sys.file_exists par then [ par ] else []) @ bundled_libs_in bin_dir

(* The archive's payload: [par] at the top level or one directory down, plus
   the bundled libraries beside it or beside the archive root. *)
let package_files ~staging =
  let main =
    let direct = Filename.concat staging "par" in
    if Sys.file_exists direct then Some direct else find_par_in staging
  in
  match main with
  | None -> None
  | Some main ->
    let dir = Filename.dirname main in
    let roots = if dir = staging then [ staging ] else [ dir; staging ] in
    let libs =
      List.concat_map (fun d -> bundled_libs_in d) roots
      |> List.sort_uniq compare
    in
    Some (main, libs)

let copy_into src dst =
  let tmp = dst ^ ".new" in
  let ic = open_in_bin src in
  let oc = open_out_bin tmp in
  (try
     let buf = Bytes.create 65536 in
     let rec copy () =
       let n = input ic buf 0 (Bytes.length buf) in
       if n > 0 then begin
         output oc buf 0 n;
         copy ()
       end
     in
     copy ();
     (try Unix.fsync (Unix.descr_of_out_channel oc) with _ -> ());
     close_out oc;
     close_in ic;
     (try Unix.chmod tmp (Unix.stat src).Unix.st_perm with _ -> ());
     Unix.rename tmp dst
   with exn ->
     (try close_out_noerr oc with _ -> ());
     (try close_in_noerr ic with _ -> ());
     (try Sys.remove tmp with _ -> ());
     raise exn)

let move_into src dst =
  try Unix.rename src dst
  with Unix.Unix_error (Unix.EXDEV, _, _) -> copy_into src dst

(* v0.18.11 (#47): install a package as one transaction. Every destination is
   backed up, every file is placed, the new binary is smoke-tested, and any
   failure restores the old set completely - never a new binary over old
   libraries. *)
let install_files_core ~(files : (string * string) list)
    ~(smoke : unit -> (unit, string) result) :
    (unit, [> `Rename_failed of string | `Smoke_test_failed of string ])
    result =
  let backups = List.map (fun (_, dst) -> (dst, dst ^ ".old")) files in
  let placed = ref [] in
  let restore () =
    List.iter (fun dst -> try Sys.remove dst with _ -> ()) !placed;
    placed := [];
    List.iter
      (fun (dst, old) ->
         if Sys.file_exists old then
           try Unix.rename old dst with
           | Unix.Unix_error (e, _, _) ->
             Printf.eprintf
               "[upgrade] rollback failed for %s: %s (old file kept at %s)\n%!"
               dst (Unix.error_message e) old)
      backups
  in
  let rec backup = function
    | [] -> Ok ()
    | (_, dst) :: tl ->
      let old = dst ^ ".old" in
      if Sys.file_exists dst then
        (try
           if Sys.file_exists old then Sys.remove old;
           Unix.rename dst old;
           backup tl
         with Unix.Unix_error (e, _, _) ->
           Error
             (`Rename_failed
               (Printf.sprintf "cannot back up %s: %s" dst
                  (Unix.error_message e))))
      else backup tl
  in
  let rec place = function
    | [] -> Ok ()
    | (src, dst) :: tl ->
      (try
         move_into src dst;
         placed := dst :: !placed;
         place tl
       with
       | Unix.Unix_error (e, _, _) ->
         Error
           (`Rename_failed
             (Printf.sprintf "cannot install %s from %s: %s" dst src
                (Unix.error_message e)))
       | Sys_error m -> Error (`Rename_failed m))
  in
  match backup files with
  | Error e -> restore (); Error e
  | Ok () ->
    (match place files with
     | Error e -> restore (); Error e
     | Ok () ->
       (match smoke () with
        | Ok () ->
          List.iter (fun (_, old) -> try Sys.remove old with _ -> ()) backups;
          Ok ()
        | Error msg ->
          restore ();
          Error (`Smoke_test_failed msg)))

let smoke_binary ~expected ~env ~dst =
  let clock = Eio.Stdenv.clock env in
  let proc_mgr = Eio.Stdenv.process_mgr env in
  let buf = Buffer.create 256 in
  try
    Eio.Switch.run (fun smoke_sw ->
      let proc = Eio.Process.spawn ~sw:smoke_sw proc_mgr
        ~stdout:(Eio.Flow.buffer_sink buf) [dst; "--version"] in
      Eio.Fiber.first
        (fun () ->
          match Eio.Process.await proc with
          | `Exited 0 ->
            (match expected with
             | None ->
               if String.starts_with ~prefix:"par " (Buffer.contents buf)
               then Ok ()
               else Error "bad version output"
             | Some expected ->
               let expected =
                 if String.length expected > 0 && expected.[0] = 'v'
                 then String.sub expected 1 (String.length expected - 1)
                 else expected in
               (match banner_version (Buffer.contents buf) with
                | Some v when String.equal v expected -> Ok ()
                | Some v ->
                  Error
                    (Printf.sprintf
                       "installed binary reports par %s, expected %s"
                       v expected)
                | None -> Error "bad version output"))
          | `Exited n -> Error (Printf.sprintf "exit %d" n)
          | `Signaled s -> Error (Printf.sprintf "signal %d" s))
        (fun () ->
          Eio.Time.sleep clock 3.0;
          (try Eio.Process.signal proc Sys.sigkill with _ -> ());
          Error "timeout after 3s")
    )
  with exn -> Error (Printexc.to_string exn)

let atomic_replace_core ~expected ~env ~sw:_ ~src ~dst =
  install_files_core ~files:[ (src, dst) ]
    ~smoke:(fun () -> smoke_binary ~expected ~env ~dst)

(* Prebuilt install: install every file the archive carries in one go. *)
let install_staged_core ~expected ~env ~sw:_ ~staging ~bin_dir =
  match package_files ~staging with
  | None -> Error (`Rename_failed "par binary not found in archive")
  | Some (main, libs) ->
    let dest = Filename.concat bin_dir "par" in
    let files =
      (main, dest)
      :: List.map
           (fun p -> (p, Filename.concat bin_dir (Filename.basename p)))
           libs
    in
    (try Unix.chmod main 0o755 with _ -> ());
    install_files_core ~files
      ~smoke:(fun () -> smoke_binary ~expected ~env ~dst:dest)

let atomic_replace ~expected ~src ~dst =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  atomic_replace_core ~expected ~env ~sw ~src ~dst
  |> Result.map_error (function
    | `Rename_failed _ as e -> e
    | `Smoke_test_failed msg -> `Rename_failed ("smoke test: " ^ msg))

(* One flushed line per phase on stderr: a multi-megabyte download or a source
   rebuild is slow, and silence reads as a hang. stdout stays clean so callers
   can still parse the final result. *)
let info fmt = Printf.ksprintf (fun s -> Printf.eprintf "[info] %s\n%!" s) fmt

(* v0.18.6: a flaky link used to abort the whole upgrade — the Mac dogfood hit
   two transient failures (stalled connect, then EOF) before a third manual run
   worked. Downloads are retried a few times with a short pause; permanent
   errors (404, checksum mismatch) still fail immediately. *)
let download_with_retries ~clock ~(attempts : int) ~(what : string)
    (f : unit -> ('a, [> `Download_failed of string ]) result) =
  let rec go n =
    match f () with
    | Ok v -> Ok v
    | Error (`Download_failed msg) when n > 1 ->
      info "%s failed (%s); retrying in 1s (%d attempt(s) left)" what msg (n - 1);
      Eio.Time.sleep clock 1.0;
      go (n - 1)
    | Error e -> Error e
  in
  go (max 1 attempts)


let mb bytes = float_of_int bytes /. (1024.0 *. 1024.0)

(* What an upgrade request should do, decided without touching the network so
   the guard rails are testable. [Current_is_ahead] is the case where the
   running build is newer than the release (a local build, or a tag that was
   yanked): installing the release would silently downgrade. *)
type decision =
  | Already_current
  | Current_is_ahead
  | Newer_available of string
  | Downgrade of string

let decide_upgrade ~(current : string) ~(resolved : string) ~(explicit : bool) =
  if version_components resolved = version_components current then Already_current
  else if is_newer ~latest:resolved ~current then Newer_available resolved
  else if explicit then Downgrade resolved
  else Current_is_ahead

(* --- source upgrades ------------------------------------------------------

   Platforms without a prebuilt asset (e.g. macOS Intel) used to download the
   release's install.sh and run it. That made [par upgrade] a wrapper around a
   remote shell script: the command could not say what it would do, could not
   roll back by itself, and depended on the installer's flags staying stable.
   The source path below does the same work in-process: fetch the tag's source
   archive, read the PAR requirement from its dune-project, pin/build with the
   user's own opam switch, then hand the binary to the same atomic replace +
   exact-version smoke test as the prebuilt path. *)

let env_flag name =
  match Sys.getenv_opt name with
  | Some ("1" | "true" | "yes") -> true
  | _ -> false

let command_in_path name =
  match Sys.getenv_opt "PATH" with
  | None -> false
  | Some path ->
    String.split_on_char ':' path
    |> List.exists (fun dir ->
        dir <> "" && Sys.file_exists (Filename.concat dir name))

let mkdtemp prefix =
  let path = Filename.temp_file prefix "" in
  Sys.remove path;
  Unix.mkdir path 0o700;
  path

(* [dune-project] carries `(par (>= 0.18.2-beta.20261212))`; the installer
   reads it the same way with sed. Parsing it here keeps the source path tied
   to the tag's own requirement instead of a version baked into par. *)
let par_requirement text =
  let needle = "(par (>= " in
  let nlen = String.length needle in
  let len = String.length text in
  let rec scan i =
    if i + nlen > len then None
    else if String.sub text i nlen = needle then begin
      let start = i + nlen in
      match String.index_from_opt text start ')' with
      | Some stop -> Some (String.trim (String.sub text start (stop - start)))
      | None -> None
    end else scan (i + 1)
  in
  scan 0

let read_file path =
  let ic = open_in_bin path in
  Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () ->
    really_input_string ic (in_channel_length ic))

(* v0.20.1: mobile links reset long single-stream downloads (HTTP/2 RST, TLS
   syscall) even when the asset is fine. The built-in cohttp path stays first;
   when it fails, ask the system curl for the same bytes over HTTP/1.1 in
   1 MB ranges with resume-at-chunk granularity. Each range is retried, so one
   dropped connection no longer aborts the whole upgrade. *)
let have_command name =
  Sys.command (Printf.sprintf "command -v %s >/dev/null 2>&1" name) = 0

let curl_segmented_download ~proc_mgr ~url ~what =
  if not (have_command "curl") then Error "curl is not installed"
  else begin
    let chunk_bytes = 1_000_000 in
    let buf = Buffer.create (4 * 1024 * 1024) in
    let tmp_dir =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "par-dl-%d" (Unix.getpid ()))
    in
    (try Unix.mkdir tmp_dir 0o700 with Unix.Unix_error _ -> ());
    let chunk_path = Filename.concat tmp_dir "chunk" in
    let cleanup () = (try rm_rf tmp_dir with _ -> ()) in
    Fun.protect ~finally:cleanup (fun () ->
      let rec loop offset =
        if Buffer.length buf > max_body_bytes then Error "response larger than limit"
        else begin
          let last = offset + chunk_bytes - 1 in
          let range = Printf.sprintf "%d-%d" offset last in
          let rec attempt n =
            if n <= 0 then Error (Printf.sprintf "curl failed at byte %d" offset)
            else begin
              let ok =
                try
                  Eio.Switch.run (fun sw ->
                    let p =
                      Eio.Process.spawn ~sw proc_mgr
                        [ "curl"; "-fsSL"; "--http1.1";
                          "--connect-timeout"; "20"; "--max-time"; "150";
                          "-r"; range; "-o"; chunk_path; url ]
                    in
                    match Eio.Process.await p with
                    | `Exited 0 -> true | _ -> false)
                with _ -> false
              in
              if not ok then attempt (n - 1)
              else begin
                let size =
                  try (Unix.stat chunk_path).Unix.st_size with _ -> 0 in
                if size <= 0 then attempt (n - 1)
                else begin
                  Buffer.add_string buf (read_file chunk_path);
                  (try Sys.remove chunk_path with _ -> ());
                  info "  curl: %d KB (offset %d)" (size / 1024) offset;
                  (* A server that ignores Range sends the whole body at once. *)
                  if size <> chunk_bytes then Ok ()
                  else loop (offset + size)
                end
              end
            end
          in
          attempt 5
        end
      in
      match loop 0 with
      | Ok () -> Ok (Buffer.contents buf)
      | Error e -> Error (Printf.sprintf "%s (%s)" e what))
  end

let par_host () =
  Option.value ~default:(download_host ()) (Sys.getenv_opt "PAR_PAR_MIRROR")

let run_in ~env ~proc_mgr ~label ~cwd cmd =
  info "%s" label;
  try
    let code =
      Eio.Switch.run (fun sw ->
        let argv =
          ["/bin/sh"; "-c";
           Printf.sprintf "cd %s && %s" (Filename.quote cwd) cmd] in
        let p =
          Eio.Process.spawn ~sw proc_mgr
            ~stdout:(Eio.Stdenv.stdout env)
            ~stderr:(Eio.Stdenv.stderr env) argv in
        match Eio.Process.await p with
        | `Exited n -> n
        | `Signaled s -> -s)
    in
    if code = 0 then Ok ()
    else Error (Printf.sprintf "%s failed (exit %d)" label code)
  with exn ->
    Error (Printf.sprintf "%s failed (%s)" label (Printexc.to_string exn))

let source_root dir =
  Sys.readdir dir
  |> Array.to_list
  |> List.map (fun e -> Filename.concat dir e)
  |> List.find_opt (fun p ->
      Sys.is_directory p && Sys.file_exists (Filename.concat p "dune-project"))

let install_from_source ~env ~sw ~net ~clock ~proc_mgr ~tag ~bin =
  if not (command_in_path "opam") then
    Error (`Source_build_failed
      (Printf.sprintf
         "source builds need opam on PATH (dune lives in the opam switch); install opam and retry, or run the official installer:\n  curl -fsSL https://%s/jcz2020/par-code/releases/download/%s/install.sh | bash -s -- --from-source"
         (download_host ()) tag))
  else if not (command_in_path "git") then
    Error (`Source_build_failed
      "source builds need git for the PAR SDK pin; install git and retry")
  else
    let tmp = mkdtemp "par-src-" in
    Fun.protect ~finally:(fun () -> (try rm_rf tmp with _ -> ())) (fun () ->
      let hdr = [ ("User-Agent", user_agent) ] in
      let base =
        Printf.sprintf "https://%s/jcz2020/par-code/releases/download/%s"
          (download_host ()) tag
      in
      let asset = Printf.sprintf "par-%s-source.tar.gz" tag in
      let url = base ^ "/" ^ asset in
      let* archive =
        download_with_retries ~clock ~attempts:3 ~what:"source archive"
          (fun () ->
             try
               let (s, _, _, body) =
                 http_get ~clock ~net ~sw ~headers:hdr url
               in
               if s = 200 then Ok body
               else
                 Error
                   (`Download_failed
                     (Printf.sprintf "source archive for %s: HTTP %d" tag s))
             with exn ->
               Error
                 (`Download_failed
                   (Printf.sprintf
                      "network error while downloading the source archive (%s)"
                      (Printexc.to_string exn))))
        |> Result.map_error (function
             | `Download_failed m -> `Source_build_failed m)
      in
      let* expected =
        try
          let (s, _, _, body) =
            http_get ~clock ~net ~sw ~headers:hdr (url ^ ".sha256")
          in
          if s = 200 then
            Ok
              (match String.split_on_char ' ' (String.trim body) with
               | x :: _ -> x
               | [] -> "")
          else
            Error
              (`Source_build_failed
                (Printf.sprintf "source checksum for %s: HTTP %d" tag s))
        with exn ->
          Error
            (`Source_build_failed
              (Printf.sprintf "network error while fetching the source checksum (%s)"
                 (Printexc.to_string exn)))
      in
      if expected = "" || not (verify_sha256 ~expected archive) then
        Error
          (`Source_build_failed
            "source archive checksum mismatch; nothing was changed")
      else
        let archive_path = Filename.concat tmp "source.tar.gz" in
        let oc = open_out_bin archive_path in
        output_string oc archive;
        close_out oc;
        let step label cmd =
          run_in ~env ~proc_mgr ~label ~cwd:tmp cmd
          |> Result.map_error (fun m -> `Source_build_failed m) in
        let* () =
          step "extracting source archive..."
            (Printf.sprintf "tar xzf %s" (Filename.quote archive_path)) in
        let* root =
          match source_root tmp with
          | Some root -> Ok root
          | None ->
            Error (`Source_build_failed "source archive has no dune-project") in
        let* pin =
          match par_requirement (read_file (Filename.concat root "dune-project")) with
          | Some pin -> Ok pin
          | None ->
          Error (`Source_build_failed
            "cannot read the PAR SDK requirement from dune-project") in
      let par_url =
        Printf.sprintf "https://%s/jcz2020/par.git#v%s" (par_host ()) pin in
      let with_opam cmd =
        "eval \"$(opam env 2>/dev/null)\" >/dev/null 2>&1 || true; " ^ cmd in
      let step label cmd =
        run_in ~env ~proc_mgr ~label ~cwd:root (with_opam cmd)
        |> Result.map_error (fun m -> `Source_build_failed m) in
      let* () =
        step (Printf.sprintf "pinning PAR SDK v%s..." pin)
          (Printf.sprintf "opam pin add par %s -y" (Filename.quote par_url)) in
      let* () =
        step "installing dependencies (first run can take several minutes)..."
          "opam install . --deps-only -y" in
      let* () =
        step "building par-code (this can take 2-10 minutes)..."
          "dune build" in
      let built = Filename.concat root "_build/default/bin/main.exe" in
      if not (Sys.file_exists built) then
        Error (`Source_build_failed
          "the build finished but _build/default/bin/main.exe is missing")
      else begin
        Unix.chmod built 0o755;
        info "installing to %s (smoke test runs after)..." bin;
        atomic_replace_core ~expected:(Some tag) ~env ~sw ~src:built ~dst:bin
      end)

let perform_upgrade_core ~env ~sw ?target () =
  let net = Eio.Stdenv.net env in
  let proc_mgr = Eio.Stdenv.process_mgr env in
  let current = current_version () in
  info "current: %s" current;
  let bin =
    resolve_bin_path ~executable:(executable_path ()) in
  let bin_dir = Filename.dirname bin in
  let clock = Eio.Stdenv.clock env in
  let* tag = (match target with
    | Some t ->
      let t = normalize_target t in
      info "installing requested version %s" t; Ok t
    | None ->
      info "checking latest release...";
      fetch_latest_tag_core ~net ~sw ~clock ~force:true ~timeout:10.0 ()
  ) |> Result.map_error (function
    | `Http m -> `Download_failed (Printf.sprintf "could not check the latest release (%s)" m)
    | `Offline -> `Download_failed "offline: could not reach GitHub") in
  let platform = match detect_platform () with
    | Ok p -> Some p
    | Error (`Download_failed _) -> None in
  let forced_source = env_flag "PAR_UPGRADE_FORCE_SOURCE" in
  let source_build = forced_source || platform = None in
  let plan =
    if source_build then
      if forced_source then "source build (forced by PAR_UPGRADE_FORCE_SOURCE)"
      else "source build (no prebuilt binary for this platform)"
    else match platform with
      | Some (p, _) -> "prebuilt " ^ p
      | None -> "source build" in
  info "plan: %s -> %s (%s)" current tag plan;
  let install tag =
    match platform with
    | Some (platform, ext) when not source_build ->
      let temp_archive =
        Filename.concat bin_dir (Printf.sprintf "par-upgrade-%d.tmp" (Unix.getpid ())) in
      let staging =
        Filename.concat bin_dir (Printf.sprintf "par-staging-%d" (Unix.getpid ())) in
      let cleanup () =
        (try Sys.remove temp_archive with _ -> ());
        (try rm_rf staging with _ -> ()) in
      Fun.protect ~finally:cleanup (fun () ->
        let dl = download_host () in
        let asset = Printf.sprintf "par-%s-%s.%s" tag platform ext in
        let url = Printf.sprintf "https://%s/jcz2020/par-code/releases/download/%s/%s"
          dl tag asset in
        let hdr = [("User-Agent", user_agent)] in
        let reported = ref 0 in
        let on_start length =
          match length with
          | Some n -> info "downloading %s (%.1f MB)" asset (mb n)
          | None -> info "downloading %s" asset in
        let on_chunk ~total ~length =
          if total - !reported >= 2 * 1024 * 1024 then begin
            reported := total;
            match length with
            | Some n -> info "  %.1f / %.1f MB" (mb total) (mb n)
            | None -> info "  %.1f MB" (mb total)
          end in
        let force_curl = env_flag "PAR_UPGRADE_FORCE_CURL" in
        let internal_download () =
          if force_curl then
            Error (`Download_failed "built-in download skipped (PAR_UPGRADE_FORCE_CURL=1)")
          else
            try
              let (s, _, _, body) =
                http_get ~clock ~on_start ~on_chunk ~net ~sw ~headers:hdr url in
              if s = 200 then Ok body
              else Error (`Download_failed (Printf.sprintf "%s: HTTP %d" asset s))
            with exn ->
              Error (`Download_failed
                (Printf.sprintf
                   "network error while downloading %s (%s) - nothing was changed, run it again"
                   asset (Printexc.to_string exn)))
        in
        let* archive =
          download_with_retries ~clock ~attempts:3 ~what:asset (fun () ->
              match internal_download () with
              | Ok body -> Ok body
              | Error (`Download_failed msg) ->
                info "built-in download failed; retrying with system curl (HTTP/1.1, 1 MB ranges)...";
                (match curl_segmented_download ~proc_mgr ~url ~what:asset with
                 | Ok body -> Ok body
                 | Error e ->
                   Error (`Download_failed
                     (Printf.sprintf "%s; curl fallback: %s" msg e))))
        in
        info "downloaded %.1f MB" (mb (String.length archive));
        info "verifying checksum...";
        let* () =
          let fetch_checksum () =
            try
              let (s, _, _, hash) = http_get ~clock ~net ~sw ~headers:hdr (url ^ ".sha256") in
              if s = 200 then Ok hash
              else Error (Printf.sprintf "checksum HTTP %d" s)
            with exn ->
              Error
                (Printf.sprintf "network error while fetching the checksum (%s)"
                   (Printexc.to_string exn))
          in
          match fetch_checksum () with
          | Ok hash ->
            if verify_sha256 ~expected:hash archive then Ok ()
            else Error `Checksum_mismatch
          | Error msg ->
            info "checksum fetch failed; retrying with system curl...";
            (match curl_segmented_download ~proc_mgr ~url:(url ^ ".sha256")
                     ~what:"checksum"
             with
             | Ok hash ->
               if verify_sha256 ~expected:hash archive then Ok ()
               else Error `Checksum_mismatch
             | Error e ->
               Error (`Download_failed
                 (Printf.sprintf
                    "%s; curl fallback: %s - nothing was changed, run it again"
                    msg e)))
        in
        info "extracting archive...";
        let* () =
          try
            let oc = open_out temp_archive in
            output_string oc archive; close_out oc;
            Unix.mkdir staging 0o755;
            let cmd = match ext with
              | "tar.gz" -> ["tar"; "xzf"; temp_archive; "-C"; staging]
              | "zip" -> ["unzip"; "-o"; temp_archive; "-d"; staging]
              | _ -> failwith ("Unknown format: " ^ ext) in
            let ok = Eio.Switch.run (fun sw2 ->
              let p = Eio.Process.spawn ~sw:sw2 proc_mgr cmd in
              match Eio.Process.await p with
              | `Exited 0 -> true | _ -> false) in
            if ok then Ok ()
            else Error (`Download_failed "extraction failed")
          with exn -> Error (`Download_failed (Printexc.to_string exn))
        in
        let new_bin =
          let direct = Filename.concat staging "par" in
          if Sys.file_exists direct then direct
          else match find_par_in staging with Some p -> p | None -> "" in
        if new_bin = "" then
          Error (`Download_failed "par binary not found in archive")
        else begin
          info "installing package to %s (smoke test runs after)..." bin_dir;
          match install_staged_core ~expected:(Some tag) ~env ~sw ~staging ~bin_dir with
          | Ok () -> Ok ()
          | Error (`Rename_failed m) -> Error (`Rename_failed m)
          | Error (`Smoke_test_failed m) -> Error (`Smoke_test_failed m)
        end)
    | _ -> install_from_source ~env ~sw ~net ~clock ~proc_mgr ~tag ~bin
  in
  match decide_upgrade ~current ~resolved:tag ~explicit:(Option.is_some target) with
  | Already_current ->
    info "already at %s - nothing to do" tag;
    Ok (`Up_to_date tag)
  | Current_is_ahead ->
    info "latest release is %s; running %s is newer - nothing to do" tag current;
    Ok (`Up_to_date current)
  | Newer_available t ->
    info "updating %s -> %s" current t;
    let* () = install t in
    record_latest_tag t;
    info "installed %s at %s; run 'par --version' to verify" t bin;
    Ok (`Upgraded t)
  | Downgrade t ->
    info "downgrading %s -> %s (explicit --to)" current t;
    let* () = install t in
    record_latest_tag t;
    info "installed %s at %s; run 'par --version' to verify" t bin;
    Ok (`Upgraded t)

let perform_upgrade ?target () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  perform_upgrade_core ~env ~sw ?target ()
