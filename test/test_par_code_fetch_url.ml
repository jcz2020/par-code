let ip s = Unix.inet_addr_of_string s

let test_private_addresses () =
  List.iter
    (fun s ->
       Alcotest.(check bool) ("blocked " ^ s) false
         (Par_code_fetch_url.is_public_address (ip s)))
    [ "127.0.0.1"; "10.0.0.1"; "172.16.0.1"; "192.168.1.1";
      "169.254.1.1"; "0.0.0.0"; "100.64.0.1"; "224.0.0.1";
      "::1"; "fe80::1"; "fc00::1"; "fec0::1";
      "64:ff9b::7f00:1"; "2002:7f00:1::" ];
  List.iter
    (fun s ->
       Alcotest.(check bool) ("public " ^ s) true
         (Par_code_fetch_url.is_public_address (ip s)))
    [ "8.8.8.8"; "1.1.1.1"; "93.184.216.34";
      "2606:4700:4700::1111" ]

let expect_error name url =
  match Par_code_fetch_url.check_url () url with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail (name ^ " must be rejected")

let test_url_validation () =
  expect_error "empty" "";
  expect_error "no scheme" "example.com/docs";
  expect_error "ftp" "ftp://example.com/file";
  expect_error "localhost" "http://localhost:8080";
  expect_error "loopback ip" "http://127.0.0.1/";
  expect_error "private ip" "http://192.168.1.10/";
  expect_error "credentials" "https://user:pass@example.com/";
  (match
     Par_code_fetch_url.check_url () "file:///etc/passwd"
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "file scheme must be rejected")

let () =
  Alcotest.run "par_code_fetch_url"
    [ "fetch_url", [
        Alcotest.test_case "private addresses" `Quick test_private_addresses;
        Alcotest.test_case "url validation" `Quick test_url_validation;
      ] ]
