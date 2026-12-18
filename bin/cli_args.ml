let provider_arg =
  let open Cmdliner in
  Arg.(value & opt (some string) None &
    info [ "provider" ] ~docv:"PROVIDER"
      ~doc:"LLM provider: openai|anthropic|ollama|+custom (default: from config)")

let api_key_arg =
  let open Cmdliner in
  Arg.(value & opt (some string) None &
    info [ "api-key" ] ~docv:"KEY"
      ~doc:"API key for LLM provider (overrides config)")

let api_base =
  let open Cmdliner in
  Arg.(value & opt (some string) None &
    info [ "api-base" ] ~docv:"URL"
      ~doc:"Custom API base URL (overrides config)")

let model_name =
  let open Cmdliner in
  Arg.(value & opt (some string) None &
    info [ "model" ] ~docv:"NAME"
      ~doc:"Model name (overrides config)")

let persistence_arg =
  let open Cmdliner in
  Arg.(value & opt (some string) None &
    info [ "persistence" ] ~docv:"BACKEND"
      ~doc:"Storage backend: sqlite (default: sqlite)")

let db_uri =
  let open Cmdliner in
  Arg.(value & opt (some string) None &
    info [ "db-uri" ] ~docv:"URI"
      ~doc:"SQLite database path (default: ~/.par/par.db)")

let system_prompt_arg =
  let open Cmdliner in
  Arg.(value & opt (some string) None &
    info [ "system-prompt" ] ~docv:"PROMPT"
      ~doc:"Agent system prompt (overrides config)")

let max_iterations =
  let open Cmdliner in
  Arg.(value & opt (some int) None &
    info [ "max-iterations" ] ~docv:"N"
      ~doc:"Max ReAct iterations (overrides config)")

let temperature_arg =
  let open Cmdliner in
  Arg.(value & opt (some float) None &
    info [ "temperature" ] ~docv:"FLOAT"
      ~doc:"Temperature (overrides config)")

let max_tokens_arg =
  let open Cmdliner in
  Arg.(value & opt (some int) None &
    info [ "max-tokens" ] ~docv:"N"
      ~doc:"Max tokens per LLM response")

let top_p_arg =
  let open Cmdliner in
  Arg.(value & opt (some float) None &
    info [ "top-p" ] ~docv:"FLOAT"
      ~doc:"Top-p sampling parameter (0.0-1.0)")

let workspace_arg =
  let open Cmdliner in
  Arg.(value & opt (some string) None &
    info [ "workspace" ] ~docv:"DIR"
      ~doc:"Run the agent in DIR instead of the current working directory")

let allow_edits_arg =
  let open Cmdliner in
  Arg.(value & flag &
    info [ "allow-edits" ]
      ~doc:"Allow file changes in one-shot mode after creating a pre-turn snapshot")

let image_arg =
  let open Cmdliner in
  Arg.(value & opt_all string [] &
    info [ "image" ] ~docv:"PATH"
      ~doc:"Attach a PNG, JPEG, or WebP image (repeatable; 5 MiB each, 10 MiB per turn)")

let no_parallel_tools =
  let open Cmdliner in
  Arg.(value & flag &
    info [ "no-parallel-tools" ] ~doc:"Disable parallel tool execution")

let retention_days =
  let open Cmdliner in
  Arg.(value & opt (some float) None &
    info [ "retention-days" ] ~docv:"DAYS"
      ~doc:"Event retention in days, 0=never prune (overrides config)")

let continue_id_opt =
  let open Cmdliner.Arg in
  (* v0.15.7: bare [-c] continues the most recent session, the way other agent
     CLIs do; [-c <id-or-prefix>] still picks a specific one. [opt_all] keeps
     "absent" and "bare flag" distinguishable without printing a default or
     absent sentinel in --help. *)
  value & opt_all ~vopt:"" string []
  & info ["c"; "continue"] ~docv:"[SESSION]"
      ~doc:"Continue the most recent session, or the one with the given id/prefix"

let resume_opt =
  let open Cmdliner.Arg in
  value & flag
  & info ["r"; "resume"] ~doc:"Resume the most recent session"

let goal_opt =
  let open Cmdliner.Arg in
  value & opt (some string) None
  & info ["goal"] ~docv:"GOAL"
      ~doc:"Set a goal and run autonomously until the judge verifies it (Ctrl+C pauses)"

let max_opt =
  let open Cmdliner.Arg in
  value & opt (some int) None
  & info ["max"] ~docv:"N"
      ~doc:"Start in max mode with N candidate answers (2-5), selector keeps the best"

let question_arg =
  let open Cmdliner in
  Arg.(value & pos_all string [] &
    info [] ~docv:"QUESTION..."
      ~doc:"Question to ask (may contain spaces)")

let upgrade_check_arg =
  let open Cmdliner in
  Arg.(value & flag &
    info ["check"] ~doc:"Print current vs latest version; exit 0 if up-to-date, 1 if behind")

let upgrade_to_arg =
  let open Cmdliner in
  Arg.(value & opt (some string) None &
    info ["to"] ~docv:"VERSION" ~doc:"Upgrade/downgrade to a specific version (e.g., v0.2.5)")

let upgrade_uninstall_arg =
  let open Cmdliner in
  Arg.(value & flag &
    info ["uninstall"] ~doc:"Remove the par binary and update cache (preserves config.json and par.db)")

let upgrade_purge_arg =
  let open Cmdliner in
  Arg.(value & flag &
    info ["purge"] ~doc:"Remove ALL of ~/.par/ including config and sessions (implies --uninstall; prompts y/N)")

(* Memory subcommand args *)

let memory_kind_arg =
  let open Cmdliner in
  Arg.(value & opt (some string) None &
    info ["kind"] ~docv:"KIND"
      ~doc:"Memory kind: preference|convention|insight|gotcha|task_map")

let memory_summary_arg =
  let open Cmdliner in
  Arg.(value & opt (some string) None &
    info ["summary"] ~docv:"TEXT"
      ~doc:"One-line summary for the memory index")

let memory_content_arg =
  let open Cmdliner in
  Arg.(value & opt (some string) None &
    info ["content"] ~docv:"TEXT"
      ~doc:"Full memory content text")

let memory_limit_arg =
  let open Cmdliner in
  Arg.(value & opt int 50 &
    info ["limit"; "n"] ~docv:"N"
      ~doc:"Maximum number of results (default: 50)")

let memory_id_arg =
  let open Cmdliner in
  Arg.(required & pos 0 (some string) None &
    info [] ~docv:"ID" ~doc:"Memory entry ID")

let memory_query_arg =
  let open Cmdliner in
  Arg.(required & pos 0 (some string) None &
    info [] ~docv:"QUERY" ~doc:"Full-text search query")

let memory_consent_mode_arg =
  let open Cmdliner in
  Arg.(value & pos_all string [] &
    info [] ~docv:"on|off"
      ~doc:"Enable/disable chat memory, or use 'embedding [on|off]' for an independent embedding endpoint")

let memory_older_than_arg =
  let open Cmdliner in
  Arg.(value & opt float 90.0 &
    info ["older-than"] ~docv:"DAYS"
      ~doc:"Prune memories unused for more than N days (default: 90)")

let memory_output_arg =
  let open Cmdliner in
  Arg.(value & opt string "stdout" &
    info ["o"; "output"] ~docv:"PATH"
      ~doc:"Output file path (default: stdout)")

let memory_dry_run_arg =
  let open Cmdliner in
  Arg.(value & flag &
    info ["dry-run"] ~doc:"Preview how many memories would be pruned, without deleting")

let memory_vacuum_full_arg =
  let open Cmdliner in
  Arg.(value & flag &
    info ["full"]
      ~doc:"Rewrite the whole database (VACUUM) instead of releasing free pages in place")

(* Plan subcommand args *)

let plan_limit_arg =
  let open Cmdliner in
  Arg.(value & opt int 50 &
    info ["limit"; "n"] ~docv:"N"
      ~doc:"Maximum number of plans to show (default 50)")

let plan_file_arg =
  let open Cmdliner in
  Arg.(required & pos 0 (some string) None &
    info [] ~docv:"FILE"
      ~doc:"Plan filename (e.g. 2026-07-27T14-30-00Z.md)")

let plan_older_than_arg =
  let open Cmdliner in
  Arg.(value & opt int 30 &
    info ["older-than"] ~docv:"DAYS"
      ~doc:"Delete plans older than DAYS days (default 30)")

let session_limit_arg =
  let open Cmdliner in
  Arg.(value & opt int 20 &
    info ["limit"; "n"] ~docv:"N"
      ~doc:"Maximum number of sessions to show (default 20)")

let session_id_arg =
  let open Cmdliner in
  Arg.(required & pos 0 (some string) None &
    info [] ~docv:"ID"
      ~doc:"Session ID or unique prefix")

let session_full_arg =
  let open Cmdliner in
  Arg.(value & flag &
    info [ "full" ] ~doc:"Include full tool results and system messages")

let session_yes_arg =
  let open Cmdliner in
  Arg.(value & flag &
    info [ "yes"; "y" ]
      ~doc:"Confirm deletion without an interactive prompt")

let session_output_arg =
  let open Cmdliner in
  Arg.(value & opt string "stdout" &
    info [ "o"; "output" ] ~docv:"PATH"
      ~doc:"Write exported Markdown to PATH (default: stdout)")
