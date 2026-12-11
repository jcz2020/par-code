(* Frame-construction benchmark: 100 / 1,000 / 10,000 transcript entries.
   The first frame computes the per-entry height cache; "steady" is the mean of
   four subsequent frames, which is what a live turn pays. *)

let time_one (n : int) =
  let t = Par_code_screen.create_headless ~width:100 ~height:30 in
  for i = 1 to n do
    Par_code_screen.append_text t
      (Printf.sprintf "entry %d: a representative transcript line with text" i)
  done;
  let t0 = Unix.gettimeofday () in
  let _ = Par_code_screen.frame t in
  let first = Unix.gettimeofday () -. t0 in
  let t1 = Unix.gettimeofday () in
  for _ = 1 to 4 do
    let _ = Par_code_screen.frame t in
    ()
  done;
  let steady = (Unix.gettimeofday () -. t1) /. 4.0 in
  Par_code_screen.close t;
  Printf.printf "%-6d entries: first %7.2f ms, steady %7.2f ms\n" n
    (first *. 1000.0) (steady *. 1000.0)

let () = List.iter time_one [ 100; 1000; 10000 ]
