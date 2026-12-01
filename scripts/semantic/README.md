# Search by meaning: the model

Semantic Search works with Apple's own language model as it comes. It finds far more with an open model
trained for search, run with Apple's Core ML. The model's files are not part of this repository: they are
made once, on your Mac, with `convert.py`, and kept in
`~/Library/Application Support/Explorer/SemanticModels/<name>/` (`model.mlmodelc`, `vocab.txt`,
`info.json`). Explorer uses the first model it finds there and reads everything again with it.

## Making the model's files

The one Explorer was tuned with is Snowflake's arctic-embed-m-v1.5 (Apache 2.0). With
[uv](https://docs.astral.sh/uv/):

    uv venv --python 3.12 env
    uv pip install --python env/bin/python torch "sentence-transformers>=3" "transformers<5" coremltools numpy
    env/bin/python convert.py Snowflake/snowflake-arctic-embed-m-v1.5 OUT \
        "Represent this sentence for searching relevant passages: " 0.33
    xcrun coremlcompiler compile OUT/model.mlpackage OUT     # makes OUT/model.mlmodelc
    mkdir -p ~/Library/Application\ Support/Explorer/SemanticModels
    mv OUT ~/Library/Application\ Support/Explorer/SemanticModels/snowflake-arctic-embed-m-v1.5

`convert.py` prints how close the converted model is to the original. Keep `transformers` below 5: newer
ones trace an operation coremltools cannot convert. The model is converted for a few fixed lengths (32 to
512 pieces): a model that takes any length is prepared anew by Core ML for every new length, and indexing
then takes minutes. The last argument, 0.33, is the score from which a match counts as close to what was
asked; under it the page greys a match out as only the nearest there is.

Explorer cuts text into the model's pieces with its own tokenizer (`WordPieceTokenizer`), which gives the
same numbers as the original for this model.

# Pictures by what they show: the picture model

With a second model on the Mac, a picture is also found by what it shows ("a dog on a beach"), not only by
the words written on it. Explorer uses the first picture model it finds in
`~/Library/Application Support/Explorer/SemanticModels/<name>/`, beside the text model, and reads the
pictures in its folders with it; a search then asks both models, and a picture counts by the better of its
two scores.

The one Explorer was tuned with is Google's EmbeddingGemma 2 (Apache 2.0): its text part and its picture
part, converted for Core ML. `convert_pictures.py` makes the folder Explorer reads from a published
conversion that holds `EmbeddingGemma2Text.mlpackage`, `EmbeddingGemma2Vision.mlpackage`,
`embeddings.bf16`, `position_embeddings.f16`, `tokenizer.json` and `config.json`:

    env/bin/python convert_pictures.py SOURCE OUT --compile     # needs coremltools
    mv OUT ~/Library/Application\ Support/Explorer/SemanticModels/embeddinggemma-2-pictures

`OUT` then holds `picture.json` (what Explorer needs to know: the lengths the text part takes, how many
pieces a picture gets, and the two numbers that say how a picture's closeness reads beside the text model's
scores), `tokenizer.bin` (the model's vocabulary as `PairMergeTokenizer` reads it), the model's two tables,
and the two compiled models. About 830 MB in all.

Explorer cuts words into the model's pieces with its own tokenizer (`PairMergeTokenizer`), which gives the
same numbers as the original over ten thousand texts compared (questions, documents, source code, odd
characters), and brings a picture to the model's size and patches with its own code (`PictureSizing`,
`CoreMLPictureEmbedding`).

Measured on the Flickr30k test set (1,000 photographs with five captions each; the question is a caption,
the answer its photograph, among the other 999): the right photograph comes first for 84 or 85 captions in
100 and is among the first ten for 98.

# Exact words

A model's vector does not hold a number, a code or an unusual name exactly. So the index also keeps, for
each file, the words of that kind it holds (anything with a digit in it, and words the text model has no
piece of its own for), and a file that holds the ones asked for stands higher (`RareWords`,
`SemanticIndex.wordsWeight`). Words the model knows count by meaning alone, as before.
