-- v4 WP07 hygiene: helper internal payout tidak perlu dipanggil klien (dipakai di dalam fungsi SECURITY DEFINER saja).
revoke execute on function public.st_payout_inflight(uuid, uuid), public.st_payout_gate_ok(uuid), public.st_payout_gate_fail(uuid), public.st_payout_cfg() from authenticated;
