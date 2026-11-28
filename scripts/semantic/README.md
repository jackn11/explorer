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
