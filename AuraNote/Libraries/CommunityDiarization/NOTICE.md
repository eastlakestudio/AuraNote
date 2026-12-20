# Community-1 offline speaker diarization

AuraNote includes five artifacts from the [Fluid Inference Core ML distribution](https://huggingface.co/FluidInference/speaker-diarization-coreml/tree/1ed7a662fdc7109e36d822db793ee6eebdaf8594). They are the compiled Segmentation, FBank, Embedding and PldaRho models, and the PLDA parameters JSON file. Their contents match the corresponding SHA-256 hashes in the [publisher’s provenance record](https://huggingface.co/FluidInference/speaker-diarization-coreml/blob/df2625a/provenance.json).

The original [Community-1 pipeline](https://huggingface.co/pyannote/speaker-diarization-community-1) is by pyannote, with WeSpeaker speaker embeddings and PLDA parameters from Brno University of Technology, BUT Speech@FIT. Fluid Inference adapted these models for Core ML, split the FBank frontend from the embedding backend, and applied mixed precision and fixed or enumerated input shapes. AuraNote distributes the converted files unchanged under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). See the [upstream attribution notice](https://huggingface.co/FluidInference/speaker-diarization-coreml/blob/7eab74f/NOTICE.md).

## Research credits

- Alexis Plaquet and Hervé Bredin. *Powerset multi-class cross entropy loss for neural speaker diarization*. INTERSPEECH 2023.
- Hongji Wang, Chengdong Liang, Shuai Wang, Zhengyang Chen, Binbin Zhang, Xiang Xu, Yankai Deng and Yanmin Qian. *WeSpeaker: A Research and Production Oriented Speaker Embedding Learning Toolkit*. ICASSP 2023.
- Federico Landini, Ján Profant, Mireia Diez and Lukáš Burget. *Bayesian HMM clustering of x-vector sequences (VBx) in speaker diarization: theory, implementation and analysis on standard tasks*. Computer Speech & Language, 2022.

## Runtime licenses

[FluidAudio](https://github.com/FluidInference/FluidAudio/tree/4f2da071b5c4d2fd948676163fb55a4a78e5de3c) and the [VBx implementation](https://github.com/BUTSpeechFIT/VBx) (copyright 2021–2024 BUT Speech@FIT) use the [Apache License 2.0](Licenses/Apache-2.0.txt). The fastcluster implementation by Daniel Müllner and Google is distributed under the [BSD license](Licenses/fastcluster.txt).
