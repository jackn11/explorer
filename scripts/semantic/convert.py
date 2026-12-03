"""Converts a BERT-family embedding model to Core ML for Explorer: the model (CLS vector, length 1), its
vocabulary and a small info file. usage: convert.py MODEL OUT_FOLDER QUERY_PREFIX [CLOSE_SCORE]

CLOSE_SCORE is the score from which a match counts as close to what was asked (measured for the model; see
README.md). Without it Explorer makes no difference between a close match and the nearest there is.

The model is converted once for each length it takes (32 to 512 pieces), and the five are kept in one compiled
model as functions that share their weights (embed_32 … embed_512). In each, every shape is fixed, the
attention is written out step by step and the mask is plain arithmetic: that is what the neural engine takes.
(Converted as one function for a list of lengths, Core ML ran none of the model on the neural engine; with
fixed shapes but the attention as PyTorch's one fused step, the neural engine refused it.)"""
import sys, os, json, shutil, tempfile
import numpy as np, torch, coremltools as ct
from transformers import AutoModel, AutoTokenizer
name, out, prefix = sys.argv[1], sys.argv[2], sys.argv[3]
close = float(sys.argv[4]) if len(sys.argv) > 4 else None
os.makedirs(out, exist_ok=True)
tok = AutoTokenizer.from_pretrained(name)
# ("eager": the attention as separate steps.)
model = AutoModel.from_pretrained(name, add_pooling_layer=False, attn_implementation="eager").eval()
class Wrap(torch.nn.Module):
    def __init__(self, m):
        super().__init__(); self.m = m
    def forward(self, input_ids, attention_mask):
        hidden = self.m.embeddings(input_ids=input_ids)
        # Added to the attention's scores: nothing for a piece that is there, a large negative number for padding.
        mask = (attention_mask[:, None, None, :].to(torch.float32) - 1.0) * 1e4
        h = self.m.encoder(hidden, attention_mask=mask).last_hidden_state[:, 0]
        return torch.nn.functional.normalize(h, dim=-1)
wrapped = Wrap(model).eval()
# What the original gives for a few texts of different lengths, to compare the converted model with.
TEXTS = ["kite", prefix + "how long to proof a rye loaf", " ".join(["%d swallows nested under the barn roof this spring." % i for i in range(60)])]
def original(text):
    enc = tok([text], return_tensors="pt", truncation=True, max_length=512)
    with torch.no_grad():
        h = model(input_ids=enc["input_ids"], attention_mask=enc["attention_mask"]).last_hidden_state[:, 0]
    return torch.nn.functional.normalize(h, dim=-1).numpy()[0], int(enc["input_ids"].shape[1])
originals = [original(text) for text in TEXTS]
# A few fixed lengths: a passage is padded up to the next one.
SIZES = [32, 64, 128, 256, 512]
FUNCTIONS = "embed_"
compiled = out + "/engine.mlmodelc"
if os.path.exists(compiled): shutil.rmtree(compiled)
with tempfile.TemporaryDirectory() as parts:
    made = ct.utils.MultiFunctionDescriptor()
    for size in SIZES:
        ex = tok(["the swallows came back to the barn in spring"], return_tensors="pt", padding="max_length", max_length=size)
        with torch.no_grad():
            traced = torch.jit.trace(wrapped, (ex["input_ids"], ex["attention_mask"]), strict=False)
        part = ct.convert(traced,
            inputs=[ct.TensorType(name="input_ids", shape=(1, size), dtype=np.int32), ct.TensorType(name="attention_mask", shape=(1, size), dtype=np.int32)],
            outputs=[ct.TensorType(name="embedding", dtype=np.float16)],
            minimum_deployment_target=ct.target.macOS15, compute_precision=ct.precision.FLOAT16, convert_to="mlprogram")
        part.save(f"{parts}/{size}.mlpackage")
        made.add_function(f"{parts}/{size}.mlpackage", src_function_name="main", target_function_name=f"{FUNCTIONS}{size}")
    made.default_function_name = f"{FUNCTIONS}{SIZES[-1]}"
    package = f"{parts}/model.mlpackage"
    ct.utils.save_multifunction(made, package)
    ct.utils.compile_model(package, compiled)
    tok.save_vocabulary(out)
    dim = int(model.config.hidden_size)
    json.dump({"name": name.split("/")[-1], "source": name, "dimension": dim, "maxTokens": 512, "queryPrefix": prefix,
               "lowercases": bool(getattr(tok, "do_lower_case", True)), "pooling": "cls", "sizes": SIZES, "functions": FUNCTIONS,
               **({"closeScore": close} if close is not None else {})}, open(out + "/info.json", "w"), indent=1)
    # How close the converted model is to the original. (Asked of the compiled model, which is what Explorer
    # loads: loading the package a second time in one process stops coremltools 9.)
    worst = 1.0
    for text, (ref, count) in zip(TEXTS, originals):
        size = next(n for n in SIZES if n >= count)
        ml = ct.models.CompiledMLModel(compiled, ct.ComputeUnit.CPU_ONLY, function_name=f"{FUNCTIONS}{size}")
        padded = tok([text], return_tensors="np", truncation=True, padding="max_length", max_length=size)
        got = ml.predict({"input_ids": padded["input_ids"].astype(np.int32), "attention_mask": padded["attention_mask"].astype(np.int32)})["embedding"][0].astype(np.float32)
        worst = min(worst, float(np.dot(ref, got) / (np.linalg.norm(ref) * np.linalg.norm(got))))
print("converted", name, "dimension", dim, "closeness to the original (1 is identical):", round(worst, 5))
