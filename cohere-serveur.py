"""Serveur de reconnaissance vocale Cohere Transcribe (transcribe.cpp) qui imite whisper-server :
POST /inference (multipart : file = WAV 16 kHz mono, language, response_format…) → JSON « verbose_json »
avec text, segments[{text, start, end, avg_logprob, no_speech_prob}].
L'appli SousTitres Télé l'utilise à la place de whisper-server quand reglages-tele.txt contient asr=cohere.

Lancement : venv-transcribe/bin/python3 -I cohere-serveur.py <modele.gguf> <port>
(variable TRANSCRIBE_LIBRARY = chemin de libtranscribe.dylib)
Mesuré le 3/12 sur une chaîne syrienne : entend nettement mieux que Whisper turbo dialectal, en ≈ 0,2 s par morceau."""
import sys, io, json, math, re, time, wave, threading
from http.server import HTTPServer, BaseHTTPRequestHandler
import numpy as np
import transcribe_cpp as T

MODELE, PORT = sys.argv[1], int(sys.argv[2])
DEBUG = "--debug" in sys.argv
modele = T.Model(MODELE)
session = modele.session()
# Détecteur de voix (Silero) : sur la musique ou l'ambiance, Cohere invente des phrases en arabe littéraire
# (« إذا لم تكن هناك أي شخص… », « لا تنسوا الاشتراك في القناة »). Mesuré le 3/12 : sur ces morceaux, aucun instant
# ne dépasse 0,5 de probabilité de voix ; les vraies répliques, même courtes, montent à 0,67 et plus.
import os
VAD_SEUIL = float(os.environ.get("VAD_SEUIL", "0.5"))
_vad_chemin = os.path.join(os.path.dirname(os.path.abspath(__file__)), "asr-essais/silero/silero-vad-v6.2-F32.gguf")
vad = T.Model(_vad_chemin).vad_session() if os.path.exists(_vad_chemin) else None
verrou = threading.Lock()

# balises que le modèle écrit sur la musique ou le bruit : « @@@موسيقى », « (موسيقى مبهجة) », « [ضحك] »
BALISES = re.compile(r"(@@@|###)\S*|[\(\[][^\)\]]*(موسيقى|ضوضاء|تصفيق|ضحك|موسيقا|music|applause|laughter)[^\)\]]*[\)\]]", re.I)

def nettoyer(t):
    t = BALISES.sub(" ", t)
    t = t.replace("@", " ").replace("#", " ")
    t = re.sub(r"[\u064B-\u0652\u0670\u0640]", "", t)   # voyelles (harakat) et tatwil : « وَالْكَوْلُ » → « والكول »
    return re.sub(r"\s+", " ", t).strip(" -")

INVENTIONS = re.compile(r"الاشتراك في القناة|اشتركوا في القناة|لا تنسوا الاشتراك|ترجمة نانسي|شكرا للمشاهدة")

def voix_max(pcm):
    if vad is None: return 1.0
    p = vad.run(np.ascontiguousarray(pcm, dtype=np.float32)).probs
    return max(p) if p else 0.0

def transcrire(pcm, langue):
    v = voix_max(pcm)
    if v < VAD_SEUIL:
        print(f"sans voix ({v:.2f}) : ignoré", flush=True)
        return "", -5.0, 0, 0
    kw = {"language": langue} if langue and langue != "auto" else {}
    with verrou:
        try:
            r = session.run(np.ascontiguousarray(pcm, dtype=np.float32), **kw)
        except T.OutputTruncated as e:        # boucle de répétition coupée : on garde le début
            r = e.partial_result
        except Exception:
            if not kw: raise
            r = session.run(np.ascontiguousarray(pcm, dtype=np.float32))   # langue non prise en charge : sans
    if r is None: return "", -5.0, 0, 0
    texte = nettoyer(r.text or "")
    if INVENTIONS.search(texte): print(f"invention écartée | {texte}", flush=True); texte = ""
    if DEBUG: print("jetons", len(r.tokens), [(tk.text, round(tk.p, 3)) for tk in r.tokens[:12]], flush=True)
    ps = [tk.p for tk in r.tokens if tk.p == tk.p and tk.p > 0 and tk.text.strip() and not tk.text.startswith("<|")]
    lp = sum(math.log(p) for p in ps) / len(ps) if ps else (0.0 if texte else -5.0)
    t0 = min((s.t0_ms for s in r.segments), default=0) / 1000
    t1 = max((s.t1_ms for s in r.segments), default=0) / 1000
    return texte, lp, t0, t1

def lire_multipart(corps, entete):
    b = re.search(r'boundary="?([^";]+)"?', entete).group(1).encode()
    champs = {}
    for partie in corps.split(b"--" + b):
        if b"\r\n\r\n" not in partie: continue
        tete, val = partie.split(b"\r\n\r\n", 1)
        m = re.search(rb'name="([^"]+)"', tete)
        if m: champs[m.group(1).decode()] = val[:-2] if val.endswith(b"\r\n") else val
    return champs

class Gestion(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def repondre(self, code, obj):
        d = json.dumps(obj, ensure_ascii=False).encode()
        self.send_response(code); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(d))); self.end_headers(); self.wfile.write(d)
    def do_GET(self):
        self.repondre(200, {"status": "ok", "modele": MODELE})
    def do_POST(self):
        try:
            n = int(self.headers.get("Content-Length", 0))
            champs = lire_multipart(self.rfile.read(n), self.headers.get("Content-Type", ""))
            with wave.open(io.BytesIO(champs["file"])) as w:
                pcm = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").astype(np.float32) / 32768
            langue = champs.get("language", b"ar").decode().strip()
            t = time.time()
            texte, lp, t0, t1 = transcrire(pcm, langue)
            duree = len(pcm) / 16000
            print(f"{time.time()-t:.2f} s lp{lp:.2f} | {texte}", flush=True)
            seg = [{"text": texte, "start": t0, "end": t1 if t1 > t0 else duree, "avg_logprob": lp, "no_speech_prob": 0.0}] if texte else []
            lg = langue
            if langue == "auto":   # détection simple par l'écriture : Cohere arabe transcrit aussi le français
                ar_ = sum(1 for c in texte if "\u0600" <= c <= "\u06ff"); la = sum(1 for c in texte if c.isascii() and c.isalpha())
                lg = "fr" if la > ar_ else "ar"
            self.repondre(200, {"text": texte, "language": lg if lg != "auto" else "ar",
                                "detected_language": "arabic" if lg in ("ar", "auto") else ("french" if lg == "fr" else lg), "segments": seg})
        except Exception as e:
            self.repondre(500, {"error": str(e)})

# chauffe
transcrire(np.zeros(16000, dtype=np.float32), "ar")
print(f"Cohere prêt sur le port {PORT} : {MODELE}", flush=True)
HTTPServer(("127.0.0.1", PORT), Gestion).serve_forever()
