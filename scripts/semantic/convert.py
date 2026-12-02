"""Converts a BERT-family embedding model to Core ML for Explorer as a static multi-function ML Program
(`embed_32`, `embed_64`, `embed_128`, `embed_256`, `embed_512`) with shared weights, eliminating dynamic
`shape`/`tile`/`reshape` MIL ops so Core ML compiles the graph onto the Apple Neural Engine (~1-4% CPU
instead of 300-400% CPU).

usage: convert.py MODEL OUT_FOLDER QUERY_PREFIX [CLOSE_SCORE]

CLOSE_SCORE is the score from which a match counts as close to what was asked (measured for the model; see
README.md). Without it Explorer makes no difference between a close match and the nearest there is."""
import json, os, shutil, sys, tempfile
import numpy as np, torch, coremltools as ct
from transformers import AutoModel, AutoTokenizer

name, out, prefix = sys.argv[1], sys.argv[2], sys.argv[3]
close = float(sys.argv[4]) if len(sys.argv) > 4 else None
os.makedirs(out, exist_ok=True)
tok = AutoTokenizer.from_pretrained(name)
model = AutoModel.from_pretrained(name, add_pooling_layer=False).eval()

class Wrap(torch.nn.Module):
    def __init__(self, m):
        super().__init__()
        self.m = m
    def forward(self, input_ids, attention_mask):
        h = self.m(input_ids=input_ids, attention_mask=attention_mask).last_hidden_state[:, 0]
        return torch.nn.functional.normalize(h, dim=-1)

wrapped = Wrap(model)
# Fixed per-length static functions (no EnumeratedShapes): each function has constant tensor shapes
# throughout the MIL graph, avoiding dynamic shape/tile/reshape ops that block ANE compilation.
SIZES = [32, 64, 128, 256, 512]
FUNCTION_PREFIX = "embed_"
package_path = os.path.join(out, "model.mlpackage")
if os.path.exists(package_path):
    shutil.rmtree(package_path)

with tempfile.TemporaryDirectory() as tmp:
    desc = ct.utils.MultiFunctionDescriptor()
    for size in SIZES:
        ex = tok(["the swallows came back to the barn in spring"], return_tensors="pt", padding="max_length", max_length=size)
        with torch.no_grad():
            traced = torch.jit.trace(wrapped, (ex["input_ids"], ex["attention_mask"]), strict=False)
        part = ct.convert(
            traced,
            inputs=[
                ct.TensorType(name="input_ids", shape=(1, size), dtype=np.int32),
                ct.TensorType(name="attention_mask", shape=(1, size), dtype=np.int32),
            ],
            outputs=[ct.TensorType(name="embedding")],
            minimum_deployment_target=ct.target.macOS15,
            compute_precision=ct.precision.FLOAT16,
            convert_to="mlprogram",
        )
        part_path = os.path.join(tmp, f"{FUNCTION_PREFIX}{size}.mlpackage")
        part.save(part_path)
        desc.add_function(part_path, src_function_name="main", target_function_name=f"{FUNCTION_PREFIX}{size}")
    desc.default_function_name = f"{FUNCTION_PREFIX}512"
    ct.utils.save_multifunction(desc, package_path)

tok.save_vocabulary(out)
dim = int(model.config.hidden_size)
json.dump({
    "name": name.split("/")[-1],
    "source": name,
    "dimension": dim,
    "maxTokens": 512,
    "queryPrefix": prefix,
    "lowercases": bool(getattr(tok, "do_lower_case", True)),
    "pooling": "cls",
    "sizes": SIZES,
    "functionPrefix": FUNCTION_PREFIX,
    **({"closeScore": close} if close is not None else {}),
}, open(os.path.join(out, "info.json"), "w"), indent=1)

# Verify numerical fidelity across lengths against PyTorch.
worst = 1.0
for text in ["kite", prefix + "how long to proof a rye loaf", " ".join(["%d swallows nested under the barn roof this spring." % i for i in range(60)])]:
    enc = tok([text], return_tensors="pt", truncation=True, max_length=512)
    with torch.no_grad():
        ref = wrapped(enc["input_ids"], enc["attention_mask"]).numpy()[0]
    size = next(n for n in SIZES if n >= enc["input_ids"].shape[1])
    ml = ct.models.MLModel(package_path, function_name=f"{FUNCTION_PREFIX}{size}")
    padded = tok([text], return_tensors="np", truncation=True, padding="max_length", max_length=size)
    got = ml.predict({"input_ids": padded["input_ids"].astype(np.int32), "attention_mask": padded["attention_mask"].astype(np.int32)})["embedding"][0]
    worst = min(worst, float(np.dot(ref, got) / (np.linalg.norm(ref) * np.linalg.norm(got))))
print("converted", name, "dimension", dim, "static multifunction ANE closeness to original (1 is identical):", round(worst, 5))
