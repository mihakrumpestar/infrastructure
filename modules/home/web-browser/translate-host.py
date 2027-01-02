"""English translation over Chromium native messaging. No server or disk cache."""

import json
from pathlib import Path
import re
import struct
import sys

import ctranslate2
import sentencepiece

model = Path(sys.argv[1])
tokenizer = sentencepiece.SentencePieceProcessor(model_file=str(model / "sentencepiece.bpe.model"))
engine = ctranslate2.Translator(str(model), device="cpu", compute_type="int8", intra_threads=4)


def translate(texts):
    # Split by tokens, not characters: a single paragraph can exceed the model's
    # context limit, especially for languages written without spaces.
    batches = {}
    owners = []
    for index, text in enumerate(texts):
        for sentence in re.split(r"(?<=[.!?。！？])\s+", text):
            pieces = tokenizer.encode(sentence, out_type=str)
            for offset in range(0, len(pieces), 256):
                tokens = tuple(pieces[offset:offset + 256])
                owners.append((index, batches.setdefault(tokens, len(batches))))
    # SMaLL-100 takes the target language at the start of each source segment.
    results = engine.translate_batch(
        [["__en__", *tokens, "</s>"] for tokens in batches],
        beam_size=1, max_batch_size=16, max_decoding_length=480,
        replace_unknowns=True,
    )
    output = [[] for _ in texts]
    decoded = [tokenizer.decode(result.hypotheses[0]) for result in results]
    for index, segment in owners:
        output[index].append(decoded[segment])
    return [" ".join(parts) or original for parts, original in zip(output, texts)]


while header := sys.stdin.buffer.read(4):
    size, = struct.unpack("=I", header)
    if size > 512 * 1024:
        break
    request = json.loads(sys.stdin.buffer.read(size))
    texts = request["texts"]
    if not isinstance(texts, list) or not 1 <= len(texts) <= 24 or not all(
        isinstance(text, str) and len(text) <= 1500 for text in texts
    ):
        break
    reply = json.dumps({"translations": translate(texts)}, ensure_ascii=False).encode()
    sys.stdout.buffer.write(struct.pack("=I", len(reply)) + reply)
    sys.stdout.buffer.flush()
