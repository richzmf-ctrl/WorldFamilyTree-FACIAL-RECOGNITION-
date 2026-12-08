# Face models: evaluation and installing your own

| Project | License | Can it run inside an iOS app? | Used how |
|---|---|---|---|
| [ageitgey/face_recognition](https://github.com/ageitgey/face_recognition) | MIT (dlib) | No (Python + dlib). Its dlib ResNet 128-D embedder can be converted to Core ML. | Its pipeline (detect → crop → 128-D embedding → euclidean ≤ 0.6) is implemented in `FaceVerifier.dlibDefault`; enable *Euclidean metric* in Settings when you install a dlib-derived model. |
| [exadel-inc/CompreFace](https://github.com/exadel-inc/CompreFace) | Apache-2.0 | No (Docker micro-services). | Not embedded. Documented as an optional **private** always-on server (see OBSERVATORY.md). |
| [OpenFace (CMU)](https://cmusatyalab.github.io/openface/) | Apache-2.0 | Model `nn4.small2.v1` (96×96 input, 128-D output) can be converted to Core ML. | Install through Settings → Local AI models; uses cosine or euclidean metric. |

## Default engine
The IPA bundles **no third-party weights**. Out of the box it uses Apple Vision for face detection and `VNGenerateImageFeaturePrintRequest` as the embedding. Feature prints are generic image descriptors, so they are **less accurate than a dedicated face model**; the default verifier therefore requires two enrolled photos and a conservative 0.82 cosine threshold. For reliable verification install a converted face model.

## Converting a model (on any computer with Python)
```bash
pip install coremltools torch onnx onnx2torch
# Example: convert an ONNX face embedder (e.g. an OpenFace or ArcFace export) to Core ML
python - <<'PY'
import coremltools as ct, onnx, torch
from onnx2torch import convert
m = convert(onnx.load("face_embedder.onnx")).eval()
x = torch.rand(1, 3, 112, 112)
traced = torch.jit.trace(m, x)
mlmodel = ct.convert(traced, inputs=[ct.ImageType(name="image", shape=x.shape, scale=1/255.0)],
                     convert_to="mlprogram")
mlmodel.save("FaceEmbedder.mlpackage")
PY
```
Copy `FaceEmbedder.mlpackage` (or a `.mlmodel`) to the iPhone's Files app, then **Settings → Local AI models → Install Core ML model**. The model is compiled on-device and must take one image input and produce one multi-array (the embedding). Re-enroll faces after switching models — templates are tagged with the model that produced them and are never compared across models.
