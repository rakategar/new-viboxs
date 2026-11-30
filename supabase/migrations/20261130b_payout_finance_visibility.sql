-- v4 WP07 fix: Operator ber-izin FINANCE_APPROVE harus bisa melihat antrean payout yang ia setujui.
-- (20261130a hanya memberi akses ke Commander & FINANCE_EVIDENCE.) Ditemukan oleh tes v4_beneficiary_payout.
drop policy if exists "payout: commander / finance" on public.st_payouts;
create policy "payout: commander / finance" on public.st_payouts for select to authenticated
  using (public.st_is_commander() or public.st_can_finance_evidence() or public.st_can_finance_approve());
