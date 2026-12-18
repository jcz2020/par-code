let test_detect () =
  let env values key = List.assoc_opt key values in
  Alcotest.(check bool) "zh locale"
    true
    (Par_code_i18n.detect ~config_language:"auto"
       ~getenv:(env [ "LANG", "zh_CN.UTF-8" ]) ()
     = Par_code_i18n.Zh_cn);
  Alcotest.(check bool) "LC_ALL wins"
    true
    (Par_code_i18n.detect ~config_language:"auto"
       ~getenv:(env [ "LC_ALL", "en_US.UTF-8"; "LANG", "zh_CN.UTF-8" ]) ()
     = Par_code_i18n.En);
  Alcotest.(check bool) "explicit config wins"
    true
    (Par_code_i18n.detect ~config_language:"zh-CN"
       ~getenv:(env [ "LANG", "en_US.UTF-8" ]) ()
     = Par_code_i18n.Zh_cn);
  Alcotest.(check bool) "empty LC_ALL falls back"
    true
    (Par_code_i18n.detect ~config_language:"auto"
       ~getenv:(env [ "LC_ALL", ""; "LANG", "zh_CN.UTF-8" ]) ()
     = Par_code_i18n.Zh_cn)

let test_catalog () =
  Alcotest.(check string) "english connect"
    "How do you want to connect?"
    (Par_code_i18n.t ~language:Par_code_i18n.En "connect.choose");
  Alcotest.(check string) "chinese connect"
    "选择连接方式"
    (Par_code_i18n.t ~language:Par_code_i18n.Zh_cn "connect.choose");
  Alcotest.(check string) "chinese connect prompt"
    "API Key（留空保留当前值）"
    (Par_code_i18n.t ~language:Par_code_i18n.Zh_cn "connect.api_key_keep");
  Alcotest.(check string) "memory consent interpolate"
    "Project memory enabled for openai (https://example.invalid/v1); use /memory consent off to disable"
    (Par_code_i18n.ts ~language:Par_code_i18n.En "memory.consent.enabled"
       [ "openai"; "https://example.invalid/v1" ]);
  Alcotest.(check string) "missing key is visible"
    "missing.key"
    (Par_code_i18n.t ~language:Par_code_i18n.Zh_cn "missing.key")

let test_process_language () =
  Fun.protect
    ~finally:(fun () -> Par_code_i18n.set_config_language "auto")
    (fun () ->
       Par_code_i18n.set_config_language "zh-CN";
       Alcotest.(check bool) "process zh"
         true
         (Par_code_i18n.current () = Par_code_i18n.Zh_cn);
       Alcotest.(check string) "translated approval"
         "运行项目代码"
         (Par_code_i18n.t "approval.project_code"))

let () =
  Alcotest.run "par_code_i18n"
    [ "i18n", [
        Alcotest.test_case "detect" `Quick test_detect;
        Alcotest.test_case "catalog" `Quick test_catalog;
        Alcotest.test_case "process language" `Quick test_process_language;
      ] ]
