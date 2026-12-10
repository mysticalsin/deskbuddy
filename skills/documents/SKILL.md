---
name: documents
description: Use to create or convert documents (PDF, DOCX, XLSX/CSV, PPTX, HTML, Markdown) or extract text from them, using tools that exist on this Mac, with results in output/.
---

# Documents: create, convert, extract

## 1. Check what is available first
```bash
command -v textutil cupsfilter pdftotext pandoc soffice python3 qlmanage sips
python3 -c 'import docx' 2>/dev/null && echo python-docx
python3 -c 'import openpyxl' 2>/dev/null && echo openpyxl
python3 -c 'import pptx' 2>/dev/null && echo python-pptx
python3 -c 'import pypdf' 2>/dev/null && echo pypdf
ls "/Applications/Google Chrome.app" "/Applications/Microsoft Word.app" "/Applications/Keynote.app" 2>/dev/null
```
Note the results in the note tool and pick the simplest route that exists. Check unfamiliar flags with `--help` or `man` before relying on them.

Installing Python packages: only into a workspace virtual environment (`python3 -m venv tmp/venv && tmp/venv/bin/pip install python-docx`), never system-wide. It needs network access; if it fails, fall back to a built-in route.

## 2. Routes by format
Write the content first as clean HTML or Markdown in `tmp/`, then convert.

**DOCX / RTF / ODT**
- `textutil -convert docx tmp/report.html -output output/report.docx` (also `rtf`, `odt`, `txt`, `html`). Headings, lists, tables, bold and links in simple HTML survive reasonably well.
- `pandoc tmp/report.md -o output/report.docx` if pandoc exists (better Markdown support).
- python-docx when you need styles, headers/footers or precise tables.

**PDF**
- Headless Chrome (best layout, if installed): `"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless --disable-gpu --print-to-pdf=output/report.pdf "file://$PWD/tmp/report.html"`. Add print CSS (`@page { margin: 18mm }`) to the HTML.
- `cupsfilter tmp/report.html > output/report.pdf` (built in; plainer layout; also works for `.txt`). Check the result is a real PDF (`file output/report.pdf`).
- From DOCX: `soffice --headless --convert-to pdf --outdir output in.docx` if LibreOffice is installed.

**XLSX / spreadsheets**
- openpyxl for real `.xlsx` (formulas, widths, header styling, freeze panes).
- Without it, write CSV (`output/data.csv`, UTF-8, quoted fields); Numbers and Excel open it. Say so in the report.

**PPTX**
- python-pptx: one idea per slide, a title plus at most ~6 short bullets, 16:9.
- Without it: build the deck as a PDF from HTML (one page per slide via `page-break-after`), or a Markdown outline, and say a native .pptx needs python-pptx or PowerPoint/Keynote.

**Extracting text**
- PDF: `pdftotext -layout in.pdf tmp/in.txt` if present; else pypdf; else PDFKit through JXA:
  `osascript -l JavaScript -e 'ObjC.import("PDFKit"); const d = $.PDFDocument.alloc.initWithURL($.NSURL.fileURLWithPath("/abs/in.pdf")); d.string.js'`
  Scanned PDFs have no text layer; say OCR is needed.
- DOCX/RTF/HTML/ODT/DOC: `textutil -convert txt in.docx -output tmp/in.txt`.
- XLSX: openpyxl, or `unzip -p in.xlsx xl/sharedStrings.xml` for a rough look.
- Images: `sips -g pixelWidth -g pixelHeight img`, convert with `sips -s format png`, then `view_image`.

## 3. Verify before you finish
- The file exists, is non-empty and is the right type (`ls -l`, `file`).
- Look at it: `qlmanage -t -s 1200 -o tmp output/report.pdf` makes a PNG thumbnail of page 1 you can check with `view_image`. For text formats, convert back to text and skim.
- Page counts: `mdls -name kMDItemNumberOfPages output/report.pdf` (may take a moment to index).

## Rules
- Deliverables go in `output/` with clear names; scratch files in `tmp/`.
- Never overwrite the user's original document; write a new file. Replacing or moving originals needs ask_user.
- Do not invent data to fill a template; leave a visible placeholder and list it in report.md.
- report.md: files produced, the route used, and any formatting limits the user should know about.

## Failure handling
- A converter missing: fall back along the routes above and say which one you used.
- Garbled characters: make sure the HTML has `<meta charset="utf-8">`.
- Chrome headless hangs or fails: add `--no-first-run`, make sure no profile prompt is blocking it, or fall back to cupsfilter.
