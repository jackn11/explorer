# Search by meaning: the model

Semantic Search works with Apple's own language model as it comes. It finds far more with an open model
trained for search, run with Apple's Core ML. The model's files are not part of this repository: they are
made once, on your Mac, with `convert.py`, and kept in
`~/Library/Application Support/Explorer/SemanticModels/<name>/` (`engine.mlmodelc`, `vocab.txt`,
`info.json`). Explorer uses the first model it finds there and reads everything again with it.

## Making the model's files

The one Explorer was tuned with is Snowflake's arctic-embed-m-v1.5 (Apache 2.0). With
[uv](https://docs.astral.sh/uv/):

    uv venv --python 3.12 env
    uv pip install --python env/bin/python "torch==2.7.0" "numpy==2.2.6" "transformers<5" "coremltools==9.0"
    env/bin/python convert.py Snowflake/snowflake-arctic-embed-m-v1.5 OUT \
        "Represent this sentence for searching relevant passages: " 0.33
    mkdir -p ~/Library/Application\ Support/Explorer/SemanticModels
    mv OUT ~/Library/Application\ Support/Explorer/SemanticModels/snowflake-arctic-embed-m-v1.5

`convert.py` prints how close the converted model is to the original. Keep `transformers` below 5 (newer
ones trace an operation coremltools cannot convert) and the versions of torch and numpy above (with newer
ones coremltools 9 stops at an error). The last argument, 0.33, is the score from which a match counts as
close to what was asked; under it the page greys a match out as only the nearest there is.

The model is converted once for each of five fixed lengths (32 to 512 pieces; a passage is padded up to
the next), kept in one compiled model as functions that share their weights, with the attention written
out step by step. In that make it runs on the neural engine. Measured on an M4, a passage alone on the
machine, beside the make Explorer published first (one function for a list of lengths, which Core ML runs on
the processor only):

| pieces | on the neural engine | processor time used | the first make, on the processor | processor time used |
|---|---|---|---|---|
| 32 | 2.8 ms | 7% of a core | 4.0 ms | 106% |
| 128 | 3.1 ms | 7% | 11.2 ms | 133% |
| 256 | 5.7 ms | 4% | 21.0 ms | 139% |
| 512 | 19.1 ms | 1% | 44.3 ms | 160% |

The two makes give the same vectors (cosine 0.9999 and more), so an index made with one is searched with
the other. A function is loaded when a passage of its length first comes; the first time ever, the system
makes it ready for the neural engine, which takes about 3 s. A question is read on the processor (a few
thousandths of a second), so that a search never waits for that.

Explorer still reads a folder that holds the first make (`model.mlmodelc`, no `functions` in `info.json`),
on the processor. The zip Explorer fetches is the folder named after the model, with the licence and a
notice beside the files:

    ditto -c -k --keepParent snowflake-arctic-embed-m-v1.5 snowflake-arctic-embed-m-v1.5.zip
    shasum -a 256 snowflake-arctic-embed-m-v1.5.zip             # goes into SemanticModelDownload.standard

Explorer cuts text into the model's pieces with its own tokenizer (`WordPieceTokenizer`), which gives the
same numbers as the original for this model.

# Pictures by what they show: the picture model

With a second model on the Mac, a picture is also found by what it shows ("a dog on a beach"), not only by
the words written on it. Explorer uses the first picture model it finds in
`~/Library/Application Support/Explorer/SemanticModels/<name>/`, beside the text model, and reads the
pictures in its folders with it; a search then asks both models, and a picture counts by the better of its
two scores.

The one Explorer was tuned with, and fetches by itself (`SemanticModelDownload.pictures`: when it was asked
for in Settings, or when the disk has more than 10 GB free), is Google's
[EmbeddingGemma 2](https://huggingface.co/google/embeddinggemma-2) (Apache 2.0): its text part and its picture
part, converted for Core ML. `convert_pictures.py` makes the folder Explorer reads from a published
conversion ([FluidInference/embeddinggemma-2-coreml](https://huggingface.co/FluidInference/embeddinggemma-2-coreml),
Apache 2.0) that holds `EmbeddingGemma2Text.mlpackage`, `EmbeddingGemma2Vision.mlpackage`,
`embeddings.bf16`, `position_embeddings.f16`, `tokenizer.json` and `config.json`:

    env/bin/python convert_pictures.py SOURCE OUT --compile     # needs coremltools
    mv OUT ~/Library/Application\ Support/Explorer/SemanticModels/embeddinggemma-2-pictures

`OUT` then holds `picture.json` (what Explorer needs to know: the lengths the text part takes, how many
pieces a picture gets, and the two numbers that say how a picture's closeness reads beside the text model's
scores), `tokenizer.bin` (the model's vocabulary as `PairMergeTokenizer` reads it), the model's two tables,
the two compiled models, and `NOTICE.txt` (whose model it is, its licence, what was changed). About 870 MB
in all.

The zip Explorer fetches is that folder, named `embeddinggemma-2-pictures`, made on the oldest macOS Explorer
runs on, with the licence beside the notice:

    env/bin/python convert_pictures.py SOURCE embeddinggemma-2-pictures --compile --licence APACHE-2.0.txt
    ditto -c -k --keepParent embeddinggemma-2-pictures embeddinggemma-2-pictures.zip
    shasum -a 256 embeddinggemma-2-pictures.zip                 # goes into SemanticModelDownload.pictures

Explorer cuts words into the model's pieces with its own tokenizer (`PairMergeTokenizer`), which gives the
same numbers as the original over ten thousand texts compared (questions, documents, source code, odd
characters), and brings a picture to the model's size and patches with its own code (`PictureSizing`,
`CoreMLPictureEmbedding`).

Measured on the Flickr30k test set (1,000 photographs with five captions each; the question is a caption,
the answer its photograph, among the other 999): the right photograph comes first for 84 or 85 captions in
100 and is among the first ten for 98.

The models run on the neural engine (`CoreMLPictureEmbedding.computeUnits`). Measured on an M4 with 24 GB,
each alone on the machine:

| | a picture | a question | a part loads in | held while pictures are read | processor time for 100 pictures and 500 questions |
|---|---|---|---|---|---|
| neural engine | 0.16 s | 5 ms | under 1 s | 0.19 GB | 2 s |
| processor | 0.4 s | 20 ms | 4 to 6 s | 0.18 to 0.28 GB | 77 s |
| graphics processor | 0.29 s | 18 ms | 3 to 6 s | 1.4 GB, of which about 0.65 GB stays for as long as the program runs | 8 s |

The first time ever a part is loaded for the neural engine (after the download, or after the system was
updated) the system makes it ready, which takes 13 s for the part that reads a question and 35 s for the
parts that read a picture, and what that first load gives runs slower than every later one. So a load that
took long is done once more (`CoreMLPictureEmbedding.part`), and the part that reads a question is made
ready as soon as the model has been fetched.

# Exact words

A model's vector does not hold a number, a code or an unusual name exactly. So the index also keeps, for
each file, the words of that kind it holds (anything with a digit in it, and words the text model has no
piece of its own for), and a file that holds the ones asked for stands higher (`RareWords`,
`SemanticIndex.wordsWeight`). Words the model knows count by meaning alone, as before.
