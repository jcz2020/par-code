(* test_par_code_embedding.ml — zero-config local embedding discovery. *)

let string_contains s sub =
  let len_s = String.length s and len_sub = String.length sub in
  let rec search i =
    if i + len_sub > len_s then false
    else if String.sub s i len_sub = sub then true
    else search (i + 1)
  in
  len_sub = 0 || search 0

let profile ?(name = "local") ?(api = Par_code_providers.Openai)
    ?(api_base = Some "http://127.0.0.1:4321/v1") () :
    Par_code_providers.profile =
  { name; api; api_base; api_key = ""; models = [ "m" ]; model = "m";
    headers = []; session_header = None }

let urls candidates =
  List.map (fun (c : Par_code_embedding.candidate) -> c.base_url) candidates

let test_candidates_order_and_loopback () =
  let defaults =
    urls (Par_code_embedding.candidates ())
  in
  Alcotest.(check (list string)) "defaults order"
    [ "http://127.0.0.1:11434/v1"; "http://127.0.0.1:1234/v1";
      "http://127.0.0.1:8080/v1"; "http://127.0.0.1:8000/v1" ]
    defaults;
  let explicit =
    urls
      (Par_code_embedding.candidates
         ~embedding_base_url:"http://127.0.0.1:9000" ())
  in
  Alcotest.(check string) "explicit base first normalized"
    "http://127.0.0.1:9000/v1" (List.hd explicit);
  let active =
    urls
      (Par_code_embedding.candidates ~active_profile:(profile ()) ())
  in
  Alcotest.(check string) "active local provider base added"
    "http://127.0.0.1:4321/v1" (List.hd active);
  let cloud =
    urls
      (Par_code_embedding.candidates
         ~active_profile:
           (profile ~api_base:(Some "https://api.example.com/v1") ())
         ())
  in
  Alcotest.(check bool) "cloud active base not probed" false
    (List.mem "https://api.example.com/v1" cloud);
  let with_env =
    urls
      (Par_code_embedding.candidates
         ~ollama_host:"127.0.0.1:11435" ())
  in
  Alcotest.(check string) "OLLAMA_HOST normalized first"
    "http://127.0.0.1:11435/v1" (List.hd with_env);
  Alcotest.(check int) "dedupe keeps one 11434 candidate" 1
    (List.length
       (List.filter
          (fun u -> String.equal u "http://127.0.0.1:11434/v1")
          with_env));
  Alcotest.(check bool) "loopback host" true
    (Par_code_embedding.is_loopback_url "http://127.0.0.1:1234/v1");
  Alcotest.(check bool) "localhost is loopback" true
    (Par_code_embedding.is_loopback_url "http://localhost:11434/v1");
  Alcotest.(check bool) "remote host not loopback" false
    (Par_code_embedding.is_loopback_url "http://192.168.1.5:1234/v1")

let test_explicit_base_credentials_are_scoped () =
  let cands =
    Par_code_embedding.candidates
      ~embedding_base_url:"https://embed.example/v1"
      ~embedding_api_key:"embed-secret"
      ~embedding_headers:[ ("X-Embed-Token", "header-secret") ]
      ~active_profile:(profile ())
      ~ollama_host:"127.0.0.1:11435" ()
  in
  let explicit =
    List.find
      (fun (c : Par_code_embedding.candidate) ->
         c.label = "embedding_base_url")
      cands
  in
  Alcotest.(check (option string)) "explicit base carries key"
    (Some "embed-secret") explicit.api_key;
  Alcotest.(check (list (pair string string))) "explicit base carries headers"
    [ ("X-Embed-Token", "header-secret") ] explicit.headers;
  let others =
    List.filter
      (fun (c : Par_code_embedding.candidate) ->
         c.label <> "embedding_base_url")
      cands
  in
  Alcotest.(check bool) "auto candidates exist" true (List.length others >= 4);
  List.iter
    (fun (c : Par_code_embedding.candidate) ->
       Alcotest.(check (option string)) ("no key on " ^ c.label) None
         c.api_key;
       Alcotest.(check (list (pair string string))) ("no headers on " ^ c.label)
         [] c.headers)
    others;
  let no_key =
    Par_code_embedding.candidates
      ~embedding_base_url:"https://embed.example/v1" ()
  in
  let explicit_no_key =
    List.find
      (fun (c : Par_code_embedding.candidate) ->
         c.label = "embedding_base_url")
      no_key
  in
  Alcotest.(check (option string)) "explicit base without key stays None"
    None explicit_no_key.api_key;
  Alcotest.(check (list (pair string string))) "explicit base without headers"
    [] explicit_no_key.headers

let test_url_normalization () =
  List.iter
    (fun (input, expected) ->
       Alcotest.(check string) ("normalize " ^ input) expected
         (Par_code_embedding.normalize_openai_base input))
    [ "http://127.0.0.1:11434", "http://127.0.0.1:11434/v1";
      "http://127.0.0.1:11434/", "http://127.0.0.1:11434/v1";
      "http://127.0.0.1:11434/v1/", "http://127.0.0.1:11434/v1";
      "127.0.0.1:1234", "http://127.0.0.1:1234/v1" ];
  Alcotest.(check (option string)) "OLLAMA_HOST no scheme"
    (Some "http://127.0.0.1:11435/v1")
    (Par_code_embedding.ollama_host_base "127.0.0.1:11435");
  Alcotest.(check (option string)) "OLLAMA_HOST has scheme and v1"
    (Some "http://localhost:11434/v1")
    (Par_code_embedding.ollama_host_base "http://localhost:11434/v1");
  Alcotest.(check (option string)) "OLLAMA_HOST missing port"
    (Some "http://localhost:11434/v1")
    (Par_code_embedding.ollama_host_base "http://localhost");
  Alcotest.(check (option string)) "OLLAMA_HOST empty" None
    (Par_code_embedding.ollama_host_base "   ")

let test_parse_model_lists () =
  let openai =
    Yojson.Safe.from_string
      {|{"data":[{"id":"mock-embed"},{"id":"mock-chat"}]}|}
  in
  Alcotest.(check (list string)) "OpenAI /v1/models preserves order"
    [ "mock-embed"; "mock-chat" ]
    (Par_code_embedding.models_from_openai_json openai);
  Alcotest.(check (list string)) "malformed list is empty" []
    (Par_code_embedding.models_from_openai_json (`String "nope"));
  let lmstudio =
    Yojson.Safe.from_string
      {|{"data":[{"id":"qwen-chat","type":"llm"},{"id":"weird-embedder","type":"embeddings"},{"id":"vlm","type":"vlm"}]}|}
  in
  Alcotest.(check (list string)) "LM Studio embedding types only"
    [ "weird-embedder" ]
    (Par_code_embedding.embedding_models_from_lmstudio_json lmstudio);
  let ollama =
    Yojson.Safe.from_string
      {|{"models":[{"name":"nomic-embed-text:latest"},{"name":"llama3:8b"}]}|}
  in
  Alcotest.(check (list string)) "Ollama /api/tags names"
    [ "nomic-embed-text:latest"; "llama3:8b" ]
    (Par_code_embedding.models_from_ollama_tags_json ollama)

let test_models_to_probe () =
  Alcotest.(check (list string)) "embedding names first"
    [ "nomic-embed-text:latest"; "bge-m3" ]
    (Par_code_embedding.models_to_probe
       [ "gpt-4o"; "nomic-embed-text:latest"; "bge-m3"; "llama3" ]);
  Alcotest.(check (list string)) "explicit LM Studio model first"
    [ "weird-embedder"; "all-minilm" ]
    (Par_code_embedding.models_to_probe
       ~explicit_embedding_models:[ "weird-embedder" ]
       [ "gpt-4o"; "all-minilm"; "weird-embedder" ]);
  Alcotest.(check (list string)) "single arbitrary model probed"
    [ "custom-model" ]
    (Par_code_embedding.models_to_probe [ "custom-model" ]);
  Alcotest.(check (list string)) "ranking cap"
    [ "e1-embed"; "e2-embed" ]
    (Par_code_embedding.models_to_probe ~limit:2
       [ "chat"; "e1-embed"; "e2-embed"; "e3-embed" ])

let test_parse_dimension () =
  let ok json =
    Par_code_embedding.parse_embedding_dimension (Yojson.Safe.from_string json)
  in
  Alcotest.(check (option int)) "openai embeddings length" (Some 3)
    (ok {|{"data":[{"embedding":[0.1,0.2,0.3],"index":0}]}|});
  Alcotest.(check (option int)) "empty data" None
    (ok {|{"data":[]}|});
  Alcotest.(check (option int)) "empty vector" None
    (ok {|{"data":[{"embedding":[]}]}|});
  Alcotest.(check (option int)) "malformed" None
    (ok {|{"error":"nope"}|})

let test_consent_filter_and_endpoint () =
  let cands =
    Par_code_embedding.candidates
      ~embedding_base_url:"https://embed.example/v1"
      ~ollama_host:"192.168.1.9:11434" ()
  in
  let seen = ref [] in
  let allowed =
    Par_code_embedding.filter_candidates
      ~allow_candidate:(fun url ->
        seen := url :: !seen;
        not (string_contains url "192.168.1.9"))
      cands
  in
  Alcotest.(check bool) "remote candidate filtered out" false
    (List.exists
       (fun (c : Par_code_embedding.candidate) ->
          string_contains c.base_url "192.168.1.9")
       allowed);
  Alcotest.(check bool) "explicit base remains" true
    (List.exists
       (fun (c : Par_code_embedding.candidate) ->
          string_contains c.base_url "embed.example")
       allowed);
  Alcotest.(check bool) "filter consulted every candidate" true
    (List.exists (fun u -> string_contains u "192.168.1.9") !seen);
  let no_env = function _ -> None in
  let cfg_with_base =
    { Par_code_config.default with
      embedding_base_url = Some "https://embed.example/v1" }
  in
  Alcotest.(check (option string)) "explicit base wins for consent"
    (Some "https://embed.example/v1")
    (Par_code_embedding.consent_endpoint
       ~getenv:(function
         | "OLLAMA_HOST" -> Some "192.168.1.9:11434"
         | _ -> None)
       cfg_with_base);
  let cfg_no_base =
    { Par_code_config.default with embedding_base_url = None }
  in
  Alcotest.(check (option string)) "OLLAMA_HOST is the consent endpoint"
    (Some "http://192.168.1.9:11434/v1")
    (Par_code_embedding.consent_endpoint
       ~getenv:(function
         | "OLLAMA_HOST" -> Some "192.168.1.9:11434"
         | _ -> None)
       cfg_no_base);
  let allowed_cfg =
    Par_code_config.set_embedding_memory_consent cfg_no_base
      "http://192.168.1.9:11434/v1" true
  in
  Alcotest.(check bool) "consent authorizes exact OLLAMA_HOST endpoint" true
    (Par_code_config.embedding_memory_allowed allowed_cfg
       "http://192.168.1.9:11434/v1");
  Alcotest.(check bool) "other endpoint stays refused" false
    (Par_code_config.embedding_memory_allowed allowed_cfg
       "http://192.168.1.9:11435/v1");
  Alcotest.(check (option string)) "falls back to active endpoint"
    (Par_code_config.embedding_endpoint cfg_no_base)
    (Par_code_embedding.consent_endpoint ~getenv:no_env cfg_no_base)

let test_auto_disable_and_status () =
  let env kv = function
    | "PAR_EMBEDDING_AUTO_DETECT" -> List.assoc_opt "PAR_EMBEDDING_AUTO_DETECT" kv
    | _ -> None
  in
  Alcotest.(check bool) "default enabled" true
    (Par_code_embedding.auto_detect_enabled ~getenv:(env []) ());
  Alcotest.(check bool) "explicit one enables" true
    (Par_code_embedding.auto_detect_enabled
       ~getenv:(env [ "PAR_EMBEDDING_AUTO_DETECT", "1" ]) ());
  List.iter
    (fun value ->
       Alcotest.(check bool) ("disables on " ^ value) false
         (Par_code_embedding.auto_detect_enabled
            ~getenv:(env [ "PAR_EMBEDDING_AUTO_DETECT", value ]) ()))
    [ "0"; "false"; "off"; "no" ];
  let off = Par_code_embedding.format_status (Off "no local source") in
  Alcotest.(check bool) "off says keyword fallback" true
    (string_contains off "keyword" && string_contains off "no local source");
  let configured =
    Par_code_embedding.format_status
      (Ready
         { origin = Configured; base_url = "https://embed.example/v1";
           model = "text-embedding-3-small"; dimension = Some 1536;
           index = Indexed })
  in
  Alcotest.(check bool) "configured status fields" true
    (string_contains configured "configured"
     && string_contains configured "text-embedding-3-small"
     && string_contains configured "1536"
     && string_contains configured "vector index ready");
  let auto_unavailable =
    Par_code_embedding.format_status
      (Ready
         { origin = Auto_local "Ollama";
           base_url = "http://127.0.0.1:11434/v1";
           model = "nomic-embed-text";
           dimension = Some 768; index = Unavailable })
  in
  Alcotest.(check bool) "auto status names origin and fallback" true
    (string_contains auto_unavailable "auto"
     && string_contains auto_unavailable "Ollama"
     && string_contains auto_unavailable "nomic-embed-text"
     && string_contains auto_unavailable "keyword fallback");
  let sync_failed =
    Par_code_embedding.format_status
      (Ready
         { origin = Auto_local "LM Studio";
           base_url = "http://127.0.0.1:1234/v1";
           model = "nomic-embed-text"; dimension = Some 768;
           index = Sync_failed "db busy" })
  in
  Alcotest.(check bool) "sync failure names reason and fallback" true
    (string_contains sync_failed "vector index sync failed"
     && string_contains sync_failed "db busy"
     && string_contains sync_failed "keyword fallback");
  let pending =
    Par_code_embedding.format_status
      (Ready
         { origin = Configured; base_url = "https://embed.example/v1";
           model = "text-embedding-3-small"; dimension = Some 1536;
           index = Pending 12 })
  in
  Alcotest.(check bool) "pending index names the count and the command" true
    (string_contains pending "pending" && string_contains pending "12"
     && string_contains pending "par memory reindex");
  let auto_dimension =
    Par_code_embedding.format_status
      (Ready
         { origin = Configured; base_url = "https://embed.example/v1";
           model = "text-embedding-3-small"; dimension = None;
           index = Indexed })
  in
  Alcotest.(check bool) "unknown dimension displays auto" true
    (string_contains auto_dimension "auto"
     && not (string_contains auto_dimension "1536 dims"))

let () =
  Alcotest.run "par_code_embedding"
    [ "embedding", [
        Alcotest.test_case "candidate order and loopback" `Quick
          test_candidates_order_and_loopback;
        Alcotest.test_case "explicit base credentials scoped" `Quick
          test_explicit_base_credentials_are_scoped;
        Alcotest.test_case "URL normalization" `Quick test_url_normalization;
        Alcotest.test_case "model list parsing" `Quick test_parse_model_lists;
        Alcotest.test_case "model probe ranking" `Quick test_models_to_probe;
        Alcotest.test_case "embedding dimension parsing" `Quick
          test_parse_dimension;
        Alcotest.test_case "consent filter and endpoint" `Quick
          test_consent_filter_and_endpoint;
        Alcotest.test_case "auto disable and status format" `Quick
          test_auto_disable_and_status;
      ] ]
