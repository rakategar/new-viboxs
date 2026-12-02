// Dinonaktifkan v4.1 (2 Des 2026): pembayaran EDU pindah ke DOKU (doku-webhook). Endpoint dibiarkan hidup agar notifikasi
// Midtrans yang tersisa mendapat jawaban jelas dan tidak pernah mengubah status order.
Deno.serve(() => new Response(JSON.stringify({ error: 'gone', detail: 'Midtrans tidak dipakai lagi; gunakan doku-webhook.' }), { status: 410, headers: { 'Content-Type': 'application/json' } }));
