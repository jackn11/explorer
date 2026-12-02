#!/usr/bin/env python3
"""Makes the files Explorer's picture search reads, from EmbeddingGemma 2 converted for Core ML.

    python3 convert_pictures.py SOURCE OUT [--compile] [--licence FILE]

SOURCE holds the converted model: EmbeddingGemma2Text.mlpackage, EmbeddingGemma2Vision.mlpackage, embeddings.bf16,
position_embeddings.f16, tokenizer.json and config.json. OUT gets: picture.json (what Explorer needs to know),
tokenizer.bin (the vocabulary's one-character pieces, byte pieces, merges and marks, as PairMergeTokenizer
reads them), tokens.bf16 and positions.f16 (linked or copied), NOTICE.txt (whose model this is, under what
licence, and what was changed), and with --compile the two models compiled (text.mlmodelc, vision.mlmodelc;
needs coremltools). --licence FILE puts a copy of the Apache License 2.0 beside them as LICENSE.txt, which a
folder that is passed on must hold.
"""
import json, os, shutil, struct, sys


NOTICE = """\
EmbeddingGemma 2, by Google (https://huggingface.co/google/embeddinggemma-2), is licensed under the Apache
License, Version 2.0 (LICENSE.txt, or https://www.apache.org/licenses/LICENSE-2.0).

These files are its text and picture parts, changed in form only: converted for Apple's Core ML by
FluidInference (https://huggingface.co/FluidInference/embeddinggemma-2-coreml, Apache License 2.0), with the
weights stored as 16-bit floats, then compiled and laid out for Explorer (https://github.com/jackn11/explorer/)
by scripts/semantic/convert_pictures.py, which also writes the model's vocabulary in a format of its own
(tokenizer.bin).
"""


def write_tokenizer(source, out):
    spec = json.load(open(os.path.join(source, "tokenizer.json"), encoding="utf-8"))
    model = spec["model"]
    assert model["type"] == "BPE" and model.get("byte_fallback"), "a byte-pair vocabulary with byte pieces is expected"
    assert spec["normalizer"] == {"type": "Replace", "pattern": {"String": " "}, "content": "▁"}, "an unexpected clean-up step"
    vocab = model["vocab"]
    characters = [(ord(piece), number) for piece, number in vocab.items() if len(piece) == 1]
    byte_pieces = [vocab.get("<0x%02X>" % value, -1) for value in range(256)]
    merges = []
    for pair in model["merges"]:
        left, right = pair if isinstance(pair, list) else pair.split(" ", 1)
        merges.append((vocab[left], vocab[right], vocab[left + right]))
    marks = [(token["id"], token["content"].encode("utf-8")) for token in spec["added_tokens"]]
    for token in spec["added_tokens"]:
        assert not token.get("normalized") and not token.get("lstrip") and not token.get("rstrip") and not token.get("single_word"), token
    unknown = vocab[model["unk_token"]]
    with open(os.path.join(out, "tokenizer.bin"), "wb") as f:
        f.write(b"EXPT" + struct.pack("<7I", 1, unknown, vocab["<bos>"], vocab["<eos>"], len(characters), len(merges), len(marks)))
        for scalar, number in sorted(characters):
            f.write(struct.pack("<II", scalar, number))
        f.write(struct.pack("<256i", *byte_pieces))
        for left, right, piece in merges:
            f.write(struct.pack("<III", left, right, piece))
        for number, text in marks:
            f.write(struct.pack("<II", number, len(text)) + text)
    return len(characters), len(merges), len(marks)


def main():
    source, out = sys.argv[1], sys.argv[2]
    os.makedirs(out, exist_ok=True)
    config = json.load(open(os.path.join(source, "config.json")))
    counts = write_tokenizer(source, out)
    for name, target in (("embeddings.bf16", "tokens.bf16"), ("position_embeddings.f16", "positions.f16")):
        path = os.path.join(out, target)
        if os.path.lexists(path):
            os.remove(path)
        try:
            os.link(os.path.join(source, name), path)
        except OSError:
            shutil.copyfile(os.path.join(source, name), path)
    vision = config["vision"]
    info = {
        "name": "embeddinggemma-2-pictures",
        "dimension": config["embedding_dim"],
        "width": config["hidden_size"],
        "scale": config["embed_scale"],
        "pieces": config["token_table"]["shape"][0],
        "sizes": sorted(v["tokens"] for k, v in config["functions"].items() if k.startswith("embed_")),
        "queryPrefix": config["prompts"]["search_query"],
        "pictureOpens": vision["boi_token_id"],
        "pictureCloses": vision["eoi_token_id"],
        "budgets": {k.split("_")[1]: v["patches"] for k, v in vision["functions"].items()},
        "budget": 140,
        "frameBudget": 70,
        # Measured for this model on 1,000 photographs with five captions each and 700 questions about none of
        # them: 95 in 100 of the questions' closest photographs lie under 0.68, 97 in 100 of the captions' own
        # photographs above it; a caption's own photograph lies at 0.76 in the middle.
        "close": 0.675,
        "closeScale": 2.0,
    }
    json.dump(info, open(os.path.join(out, "picture.json"), "w"), indent=1)
    open(os.path.join(out, "NOTICE.txt"), "w", encoding="utf-8").write(NOTICE)
    if "--licence" in sys.argv:
        shutil.copyfile(sys.argv[sys.argv.index("--licence") + 1], os.path.join(out, "LICENSE.txt"))
    if "--compile" in sys.argv:
        import coremltools as ct
        for package, name in (("EmbeddingGemma2Text.mlpackage", "text.mlmodelc"), ("EmbeddingGemma2Vision.mlpackage", "vision.mlmodelc")):
            target = os.path.join(out, name)
            if os.path.exists(target):
                shutil.rmtree(target)
            ct.utils.compile_model(os.path.join(source, package), target)
    print("one-character pieces %d, merges %d, marks %d -> %s" % (*counts, out))


if __name__ == "__main__":
    main()
