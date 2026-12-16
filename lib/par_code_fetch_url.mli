(** Bounded, host-approved URL document reader.

    This intentionally handles explicit HTTP(S) URLs only. It rejects private
    and link-local destinations, follows at most five redirects, confirms each
    new domain once per session, reuses fetched content within the session,
    enforces a 15 second deadline and 512 KiB response limit, and labels the
    result as untrusted web content. *)

val is_public_address : Unix.inet_addr -> bool
(** False for loopback, private, link-local, CGNAT, multicast, unspecified,
    broadcast, and reserved IPv4/IPv6 ranges. *)

val check_url :
  unit ->
  string ->
  (Uri.t * string, string) result
(** Validate scheme, credentials, host syntax, DNS resolution, and private
    address blocking. Returns the normalized URI and host. *)

val make_tool :
  net:[ `Generic ] Eio.Net.ty Eio.Net.t ->
  clock:_ Eio.Time.clock ->
  ui:Par_code_ui.backend ->
  Par.Types.tool_binding
(** Build the [fetch_url] binding to register in place of PAR's unrestricted
    raw fetch tool. *)
