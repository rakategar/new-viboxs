import { useEffect, useState } from 'react';
import { publicRpc } from '@viboxs/shared/backend';
import { rupiah } from '../lib/data';

interface Item {
  kind: 'ranger' | 'opc' | 'company'; display_name: string; specialization: string; summary: string; evidence: { label: string; url: string }[];
  image_url: string | null; link: string | null; product_status: string | null; income_amount: number | null; income_period: string | null; edu_graduate: boolean;
  logo_url: string | null; industry: string | null; website: string | null;
}

/**
 * Showcase Ranger & OPC (PRD §11). Data hanya dari edu_showcase(): profil PUBLIC_APPROVED dengan bukti & consent,
 * maks 5 per jenis. Kosong/gagal → section tidak dirender (tanpa kartu placeholder, SHO-007). Tidak ada tombol "hire".
 */
export default function Showcase() {
  const [items, setItems] = useState<Item[]>([]);
  useEffect(() => {
    const ac = new AbortController();
    publicRpc<Item[]>('edu_showcase', {}, ac.signal).then((x) => setItems(Array.isArray(x) ? x : [])).catch(() => {});
    return () => ac.abort();
  }, []);
  const group = (k: Item['kind']) => items.filter((x) => x.kind === k);
  const people = items.filter((x) => x.kind !== 'company');
  const companies = group('company').filter((x) => x.logo_url);
  return (
    <>
      {people.length > 0 && <section className="section section--line" aria-labelledby="sc-h">
      <div className="container stack-32">
        <div className="stack-8">
          <span className="eyebrow">Bukti, bukan janji</span>
          <h2 id="sc-h" className="h2">Karya dari ekosistem VIBOXS</h2>
          <p className="body muted maxw-460">Profil tampil hanya setelah identitas, bukti karya, dan persetujuan pemiliknya diverifikasi. Bukan jaminan hasil untuk peserta lain.</p>
        </div>
        {(['ranger', 'opc'] as const).map((k) => group(k).length > 0 && (
          <div key={k} className="stack-12">
            <span className="mono xs ls-08 muted">{k === 'ranger' ? 'RANGERS' : 'PRODUK & OPC'}</span>
            <div className="sc-grid">
              {group(k).map((x) => (
                <article key={x.display_name + x.specialization} className="sc-card">
                  {x.image_url && <img src={x.image_url} alt="" className="sc-card__img" loading="lazy" />}
                  <span className="strong lg-17">{x.display_name}</span>
                  <span className="small muted">{x.specialization}{x.product_status ? ` · ${x.product_status}` : ''}</span>
                  {x.edu_graduate && <span className="sc-tag">Lulus asesmen EDU</span>}
                  {x.summary && <p className="small">{x.summary}</p>}
                  {x.income_amount != null && x.income_period && <span className="xs-13 muted">Pendapatan terverifikasi {rupiah(x.income_amount)} · {x.income_period}</span>}
                  {x.evidence.length > 0 && (
                    <ul className="sc-ev">{x.evidence.slice(0, 3).map((e) => <li key={e.url}><a href={e.url} target="_blank" rel="noopener noreferrer nofollow">{e.label || 'Lihat bukti'} ↗</a></li>)}</ul>
                  )}
                  {x.link && <a href={x.link} target="_blank" rel="noopener noreferrer nofollow" className="xs-13 strong">Kunjungi ↗</a>}
                </article>
              ))}
            </div>
          </div>
        ))}
      </div>
    </section>}
      {companies.length > 0 && <CompanyDirectory items={companies} />}
    </>
  );
}

/**
 * v4 WP05 Company Showcase (V4-CS-001/004): logo perusahaan terverifikasi yang menyetujui penayangan.
 * Tanpa badge "Official Partner", tanpa tombol hire; link website hanya https (disaring server).
 */
function CompanyDirectory({ items }: { items: Item[] }) {
  return (
    <section className="section section--line" aria-labelledby="co-h">
      <div className="container stack-32">
        <div className="stack-8">
          <span className="eyebrow">Perusahaan</span>
          <h2 id="co-h" className="h2">Perusahaan di ekosistem VIBOXS</h2>
          <p className="body muted maxw-460">Ditampilkan atas persetujuan masing-masing perusahaan setelah verifikasi. Bukan endorsement dan bukan jaminan perekrutan.</p>
        </div>
        <ul className="cdir-grid">
          {items.map((x) => {
            const body = (<><img src={x.logo_url!} alt={`Logo ${x.display_name}`} className="cdir-card__logo" loading="lazy" /><span className="small strong">{x.display_name}</span>{x.industry && <span className="xs-13 muted">{x.industry}</span>}</>);
            return (
              <li key={x.display_name} className="cdir-card">
                {x.website ? <a href={x.website} target="_blank" rel="noopener noreferrer nofollow" className="cdir-card__in">{body}</a> : <div className="cdir-card__in">{body}</div>}
              </li>
            );
          })}
        </ul>
      </div>
    </section>
  );
}
