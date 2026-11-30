// Runs after pdf.min.js (both deferred, in order). Moved out of an inline onload handler
// so the Content-Security-Policy does not need 'unsafe-inline'.
window['pdfjs-dist/build/pdf'] = window['pdfjsLib'];
if (window['pdfjsLib']) {
  pdfjsLib.GlobalWorkerOptions.workerSrc = 'https://cdnjs.cloudflare.com/ajax/libs/pdf.js/3.11.174/pdf.worker.min.js';
}
