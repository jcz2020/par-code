let ip s = Unix.inet_addr_of_string s

let test_private_addresses () =
  List.iter
    (fun s ->
       Alcotest.(check bool) ("blocked " ^ s) false
         (Par_code_fetch_url.is_public_address (ip s)))
    [ "127.0.0.1"; "10.0.0.1"; "172.16.0.1"; "192.168.1.1";
      "169.254.1.1"; "0.0.0.0"; "100.64.0.1"; "224.0.0.1";
      "192.0.0.1"; "192.0.2.1"; "198.18.0.1"; "198.51.100.1";
      "203.0.113.1"; "240.0.0.1";
      "::"; "::1"; "::ffff:127.0.0.1"; "::ffff:10.0.0.1";
      "::ffff:169.254.1.1"; "::ffff:192.168.1.1";
      "fe80::1"; "fc00::1"; "fec0::1"; "ff02::1";
      "64:ff9b::7f00:1"; "64:ff9b:1::1"; "2002:7f00:1::";
      "100::"; "100::1"; "100:0:0:1::1";
      "2001::1"; "2001:1ff:ffff::1"; "2001:db8::1";
      "2001:2::1"; "2001:10::1";
      "3fff::1"; "3fff:fff::1"; "5f00::1" ];
  List.iter
    (fun s ->
       Alcotest.(check bool) ("public " ^ s) true
         (Par_code_fetch_url.is_public_address (ip s)))
    [ "8.8.8.8"; "1.1.1.1"; "93.184.216.34";
      "192.31.196.1"; "192.52.193.1"; "192.175.48.1";
      "2606:4700:4700::1111"; "2001:4860:4860::8888";
      "::ffff:8.8.8.8"; "2001:200::1"; "3fff:1000::1";
      "100:0:0:2::1";
      (* Globally reachable allocations inside 2001::/23 stay open. *)
      "2001:1::1"; "2001:1::2"; "2001:1::3"; "2001:3::1";
      "2001:4:112::1"; "2001:20::1"; "2001:30::1" ]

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
  expect_error "userinfo only" "https://user@example.com/";
  expect_error "unsupported ws" "ws://example.com/";
  expect_error "ipv4-mapped loopback" "http://[::ffff:127.0.0.1]/";
  expect_error "ipv4-mapped private" "http://[::ffff:192.168.1.1]/";
  expect_error "iana 100::/64" "http://100::1/";
  expect_error "iana 2001:db8::/32" "http://[2001:db8::1]/";
  expect_error "ipv6 loopback" "http://[::1]/";
  (match
     Par_code_fetch_url.check_url () "file:///etc/passwd"
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "file scheme must be rejected");
  (match Par_code_fetch_url.check_url () "https://8.8.8.8/" with
   | Ok _ -> ()
   | Error e -> Alcotest.fail ("public ipv4 url rejected: " ^ e));
  (match
     Par_code_fetch_url.check_url ()
       "http://[2606:4700:4700::1111]/"
   with
   | Ok _ -> ()
   | Error e -> Alcotest.fail ("public ipv6 url rejected: " ^ e))

let () =
  Alcotest.run "par_code_fetch_url"
    [ "fetch_url", [
        Alcotest.test_case "private addresses" `Quick test_private_addresses;
        Alcotest.test_case "url validation" `Quick test_url_validation;
      ] ]
