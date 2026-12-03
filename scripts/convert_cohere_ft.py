"""Convertit un fine-tune Cohere ASR (poids F32, tokenizer.json seulement) en GGUF BF16 pour transcribe.cpp.
Réutilise convert-cohere.py de transcribe.cpp, avec trois adaptations :
  - le tokenizer est copié depuis un GGUF Cohere arabe officiel (même vocabulaire) ;
  - les poids F32 sont lus puis passés en bf16 (dtype attendu par le script) ;
  - le writer GGUF écrit les tenseurs dans un fichier temporaire (pas 4 Go en RAM).
Usage : python -I convert_cohere_ft.py <dossier_src> <gabarit.gguf> <sortie.gguf>"""
import sys, importlib.util
from pathlib import Path
SCRIPTS = Path.home() / 'SousTitresSyrie/asr-essais/transcribe.cpp/scripts'
sys.path.insert(0, str(SCRIPTS))
import torch, gguf
from gguf import GGUFReader

src, gabarit, sortie = Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3])
spec = importlib.util.spec_from_file_location('convcohere', SCRIPTS / 'convert-cohere.py')
C = importlib.util.module_from_spec(spec); spec.loader.exec_module(C)

def tok_depuis_gguf(_chemin):
    r = GGUFReader(gabarit)
    def champ(n):
        f = r.fields[n]; return f
    f = r.fields['tokenizer.ggml.tokens']
    tokens = [bytes(f.parts[i]).decode('utf-8') for i in f.data]
    f = r.fields['tokenizer.ggml.scores']; scores = [float(f.parts[i][0]) for i in f.data]
    f = r.fields['tokenizer.ggml.token_type']; types = [int(f.parts[i][0]) for i in f.data]
    unk = r.fields.get('tokenizer.ggml.unknown_token_id')
    unk_id = int(unk.parts[unk.data[0]][0]) if unk else None
    print(f'tokenizer copié du gabarit : {len(tokens)} jetons, unk={unk_id}')
    return {'tokens': tokens, 'scores': scores, 'types': types, 'unk_id': unk_id}
C.extract_tokenizer = tok_depuis_gguf

_safe_open = C.safe_open
class SafeOpenBf16:
    def __init__(self, *a, **k): self.o = _safe_open(*a, **k)
    def __enter__(self): self.st = self.o.__enter__(); return self
    def __exit__(self, *a): return self.o.__exit__(*a)
    def keys(self): return [k[6:] if k.startswith('model.') else k for k in self.st.keys()]
    def get_tensor(self, k):
        if k == 'preprocessor.featurizer.fb':   # absent du checkpoint transformers : banc de filtres mel fixe, repris du gabarit
            import numpy as np
            t = next(t for t in GGUFReader(gabarit).tensors if t.name == 'frontend.mel_filterbank')
            a = np.array(t.data, dtype=np.float32).reshape([int(x) for x in reversed(t.shape)])
            print('banc mel repris du gabarit', a.shape)
            return torch.from_numpy(a)
        t = self.st.get_tensor(k if k.startswith('log_softmax') else 'model.' + k)
        return t.to(torch.bfloat16) if t.dtype == torch.float32 else t
C.safe_open = SafeOpenBf16

_rh = C.read_hparams
def read_hparams(config, gen):
    gen = {k: (v[0] if isinstance(v, list) else v) for k, v in gen.items()}
    return _rh(config, gen)
C.read_hparams = read_hparams

_gw = C.gguf_writer
C.gguf_writer = lambda path, arch, **kw: _gw(path, arch, use_temp_file=True, **kw)

if not (src / 'tokenizer.model').exists(): (src / 'tokenizer.model').write_bytes(b'')  # présence exigée, contenu ignoré
C.convert(src, sortie, repo_id='CohereLabs/cohere-transcribe-arabic-07-2026')
