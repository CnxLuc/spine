import { execFile } from 'node:child_process';
import { promisify } from 'node:util';

const poppler = await promisify(execFile)('pdftohtml', ['-v']).then(() => true, () => false);
export const needsPoppler = { skip: !poppler && 'Poppler is not installed' };

// The smallest PDF Poppler reads: one page a heading and a line of text each.
export function samplePdf(pages = 2) {
  const names = ['One', 'Two', ...Array.from({ length: Math.max(0, pages - 2) }, (_, i) => 'Extra ' + (i + 3))].slice(0, pages);
  const streams = names.map(t => 'BT /F1 24 Tf 50 700 Td (' + t + ' part) Tj /F1 12 Tf 0 -40 Td (A lamp in the harbour shone all night long.) Tj ET');
  const objects = ['<< /Type /Catalog /Pages 2 0 R >>', '<< /Type /Pages /Kids [' + names.map((_, i) => 4 + i * 2 + ' 0 R').join(' ') + '] /Count ' + pages + ' >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    ...streams.flatMap((s, i) => ['<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 3 0 R >> >> /Contents ' + (5 + i * 2) + ' 0 R >>',
      '<< /Length ' + s.length + ' >>\nstream\n' + s + '\nendstream']),
    '<< /Title (Harbour Lights) /Author (Ada) /CreationDate (D:20260102030405Z) >>'];
  let out = '%PDF-1.4\n';
  const offsets = objects.map((o, i) => {
    const at = out.length;
    out += (i + 1) + ' 0 obj\n' + o + '\nendobj\n';
    return at;
  });
  const xref = out.length;
  out += 'xref\n0 ' + (objects.length + 1) + '\n0000000000 65535 f \n' + offsets.map(o => String(o).padStart(10, '0') + ' 00000 n \n').join('') +
    'trailer << /Size ' + (objects.length + 1) + ' /Root 1 0 R /Info ' + objects.length + ' 0 R >>\nstartxref\n' + xref + '\n%%EOF';
  return Buffer.from(out, 'latin1');
}
