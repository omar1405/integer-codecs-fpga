"""intcodec: reference models of the integer codec cores (Golomb-Rice and frame of
reference, with delta and zigzag front ends), a container format and datasets."""
from .codecs import (CODECS, DeltaForBlock, DeltaRiceBlock, ForBlock, Params, RiceBlock, decode, delta_dec,
                     delta_enc, delta_for_dec_block, delta_for_enc_block, delta_rice_dec_block,
                     delta_rice_enc_block, encode, encoded_bits, for_dec_block, for_enc_block, header_bits,
                     rice_dec_block, rice_enc_block, rice_fields, rice_k, rice_len, split_blocks, zigzag_dec,
                     zigzag_enc)
from .container import ContainerError, dumps, loads
from .datasets import DATASETS
from .entropy import delta_entropy_bits, entropy_bits

__version__ = "1.0.0"
