# Traduction rapide arabe levantin → français (NLLB-200 600M, CTranslate2, processeur) pour les phrases en cours.
# POST /  corps = texte arabe  →  réponse JSON {"fr": "..."}
import json, re, sys, ctranslate2, sentencepiece as spm
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
d = sys.argv[1]; port = int(sys.argv[2]) if len(sys.argv) > 2 else 8180
t = ctranslate2.Translator(d, device="cpu", compute_type="int8", intra_threads=2, inter_threads=1)
sp = spm.SentencePieceProcessor(model_file=d + "/sentencepiece.bpe.model")
SENS = {"ar-fr": ("apc_Arab", "fra_Latn"), "fr-ar": ("fra_Latn", "arb_Arab")}   # arabe syrien → français ; français → arabe standard
def traduire(texte, sens="ar-fr"):
    src, cible = SENS.get(sens, SENS["ar-fr"])
    r = t.translate_batch([[src] + sp.encode(texte, out_type=str) + ["</s>"]], target_prefix=[[cible]],
                          beam_size=1, max_decoding_length=96, repetition_penalty=1.2)
    s = sp.decode(r[0].hypotheses[0][1:])
    return re.sub(r"\s+([,.،؟])", r"\1", s).strip()
traduire("مرحبا")
class H(BaseHTTPRequestHandler):
    def do_GET(self): self.send_response(200); self.end_headers(); self.wfile.write(b"ok")
    def do_POST(self):
        ar = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode("utf-8")
        b = json.dumps({"fr": traduire(ar, self.path.strip("/") or "ar-fr")}, ensure_ascii=False).encode("utf-8")
        self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(b)
    def log_message(self, *a): pass
print("prêt", flush=True)
ThreadingHTTPServer(("127.0.0.1", port), H).serve_forever()
