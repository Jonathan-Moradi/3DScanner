"""Makes redraw-encoder.onnx and redraw-decoder.onnx, the AI model that snaps a traced line to the edge.

Run on a PC:  pip install ultralytics onnx && python export_mobile_sam.py
Then copy both files next to install.sh before installing the app on the Pi."""
import torch
from ultralytics import SAM

model = SAM('mobile_sam.pt').model.eval()


class Encoder(torch.nn.Module):
    def __init__(self):
        super().__init__()
        self.encoder = model.image_encoder

    def forward(self, image):
        return self.encoder(image)


class Decoder(torch.nn.Module):
    def __init__(self):
        super().__init__()
        self.prompt, self.decoder = model.prompt_encoder, model.mask_decoder
        self.register_buffer('position', model.prompt_encoder.get_dense_pe().detach())

    def forward(self, seen, box):
        sparse, dense = self.prompt(points=None, boxes=box, masks=None)
        return self.decoder(image_embeddings=seen, image_pe=self.position, sparse_prompt_embeddings=sparse,
                            dense_prompt_embeddings=dense, multimask_output=False)[0]


image, box = torch.zeros(1, 3, 1024, 1024), torch.tensor([[100., 100., 800., 700.]])
with torch.no_grad():
    seen = Encoder()(image)
    torch.onnx.export(Encoder(), image, 'redraw-encoder.onnx', input_names=['image'], output_names=['emb'],
                      opset_version=17, dynamo=False)
    torch.onnx.export(Decoder(), (seen, box), 'redraw-decoder.onnx', input_names=['emb', 'box'],
                      output_names=['mask'], opset_version=17, dynamo=False)
