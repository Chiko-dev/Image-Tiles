"""Makes web/cutout/isnet-896.onnx from the original 180 MB model.

  pip install onnx numpy
  curl -LO https://github.com/danielgatis/rembg/releases/download/v0.0.0/isnet-general-use.onnx
  python3 tool/shrink_cutout_model.py isnet-general-use.onnx web/cutout/isnet-896.onnx

The weights are stored as 8-bit numbers with one scale per filter, and turned
back into ordinary numbers when the model loads. The results stay practically
the same. A smaller input than 1024 saves memory and time on an iPad.
"""
import sys

import numpy as np
import onnx
from onnx import helper, numpy_helper

SIDE = 896

model = onnx.load(sys.argv[1])
graph = model.graph

weights, readers = [], []
for tensor in graph.initializer:
    values = numpy_helper.to_array(tensor)
    if values.ndim != 4 or values.dtype != np.float32:
        weights.append(tensor)
        continue
    scale = np.abs(values).reshape(len(values), -1).max(1) / 127
    scale[scale == 0] = 1e-8
    small = np.clip(np.round(values / scale[:, None, None, None]), -127, 127)
    name = tensor.name
    weights += [
        numpy_helper.from_array(small.astype(np.int8), name + "_q"),
        numpy_helper.from_array(scale.astype(np.float32), name + "_s"),
        numpy_helper.from_array(np.zeros(len(scale), np.int8), name + "_z"),
    ]
    readers.append(
        helper.make_node("DequantizeLinear", [name + "_q", name + "_s", name + "_z"], [name], axis=0)
    )
nodes = list(graph.node)
del graph.node[:], graph.initializer[:]
graph.node.extend(readers + nodes)
graph.initializer.extend(weights)

# The sizes inside the model are written for an input of 1024.
made_by = {out: node for node in graph.node for out in node.output}
done = set()
for node in graph.node:
    if node.op_type != "Resize":
        continue
    for name in made_by[node.input[3]].input:
        source = made_by.get(name)
        if source is None or source.op_type != "Constant" or name in done:
            continue
        size = numpy_helper.to_array(source.attribute[0].t)
        if size.dtype.kind == "i" and size.size == 2:
            done.add(name)
            source.attribute[0].t.CopyFrom(
                numpy_helper.from_array((size * SIDE // 1024).astype(size.dtype))
            )

final = graph.output[0]
del graph.output[:], graph.value_info[:]
graph.output.append(final)
for port in (graph.input[0], graph.output[0]):
    for i in (2, 3):
        port.type.tensor_type.shape.dim[i].dim_value = SIDE
onnx.checker.check_model(model)
onnx.save(model, sys.argv[2])
