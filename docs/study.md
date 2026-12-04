# Study methods and results

**Source manuscript**  
Kirill D. Prokopchuk and Ruslan I. Sitdikov. *Inertial Data Processing and Neural Network Model Selection for Motor Activity Recognition*. Research manuscript, Saint Petersburg Electrotechnical University “LETI”, 2026.

## Data collection and windowing

The authors recorded everyday movements with wrist and leg BMI160 units sampling at 50 Hz. Each unit contributed three accelerometer and three gyroscope channels. A complete window contained 128 samples (2.56 seconds). The manuscript describes a 64-sample stride for continuous recordings, which gives 50% overlap. It also cites the TIM-Tremor subset as an additional source of recorded tremor windows. The published dataset provides pre-windowed, three-channel accelerometer samples at 50 Hz. [Dataset documentation](https://github.com/jiehu01/Parkinson-s-Disease-Tremor-Dataset#data-organization)

The manuscript reports 4,722 training, 1,121 validation and 980 test windows. The exact recording-to-split manifest and the transformations used to align the external tremor windows with the dual-sensor inputs need the original training files for verification. The dataset, training scripts and split manifest are required to rerun the comparison. This portfolio package provides the recorder, reported results and one exported model.

## Reported test results

| Model | Accuracy | Macro-F1 | Export size (KB, as reported) | Estimated RAM (KB) |
| --- | ---: | ---: | ---: | ---: |
| MLP | 0.9184 | 0.9179 | 209.6 | 102.0 |
| **CNN1D** | **0.9663** | **0.9682** | **21.4** | **59.4** |
| GRU | 0.9612 | 0.9669 | 249.9 | 102.0 |
| LSTM | 0.9357 | 0.9393 | 305.4 | 102.0 |

CNN1D correctly classified 947 of the 980 test windows. Most errors occurred between everyday activities with similar motion patterns. The RAM figures are estimates from the study. The ESP32-S3 was the target for embedded processing, and end-to-end latency on that device remains to be measured. The study evaluates motion classification on an experimental dataset. Independent clinical validation remains future work.

![CNN1D test confusion matrix showing class counts and normalized values](cnn1d-confusion-matrix.png)

*CNN1D test confusion matrix from the research manuscript.*

## Android recording format

The recorder subscribes to the sensor’s BLE notifications. It parses six signed 16-bit little-endian axis values. The 20-byte firmware format prefixes those values with a 32-bit sample counter and a 32-bit device timestamp in microseconds. The recorder also accepts the 12-byte axis-only format. CSV files include phone timestamps, the raw payload, the decoded axes and the sensor source. Wrist and leg files from one session share the recording-start suffix. For compatibility with existing logs, the `source` field retains the original wrist and leg labels (`Рука` and `Нога`).

## Exported CNN1D model

The [TensorFlow Lite file](../model/cnn1d-int8.tflite) contains an INT8 input tensor of shape `1 × 128 × 12` and an INT8 output tensor of shape `1 × 12`. The project’s input order is wrist accelerometer (`ax`, `ay`, `az`), wrist gyroscope (`gx`, `gy`, `gz`), then the same six channels from the leg sensor. The project configuration lists the output order as `buttoning`, `cutting`, `eating`, `mouse`, `sneakers`, `stairs_down`, `stairs_up`, `tea_spoon`, `teeth`, `tremor`, `walking`, `writing`.

The recorder exports raw signals. Converting them into model-ready input requires the original training-time preprocessing, including the channel units, alignment and scaling. The model file is provided for inspection alongside the study results.
