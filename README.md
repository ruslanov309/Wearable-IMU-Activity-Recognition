# Wearable IMU Activity Recognition

**Kirill D. Prokopchuk and Ruslan I. Sitdikov**  
Master’s research project, Saint Petersburg Electrotechnical University “LETI”, 2026

We built a wearable research prototype to capture motion from two BMI160 sensors and classify short windows as everyday activities or tremor. The Android recorder collects accelerometer and gyroscope samples over Bluetooth Low Energy (BLE). We compared four neural network architectures to find a compact candidate for on-device inference.

[Study methods and results](docs/study.md) · [Android recorder](recorder/) · [Quantized CNN1D model](model/cnn1d-int8.tflite)

## From sensor to model

| Stage | What we built or evaluated |
| --- | --- |
| Capture | Wrist and leg sensor prototypes used BMI160 IMUs and ESP32-C3 boards. Each IMU supplied three acceleration and three angular velocity channels. |
| Recording | The Flutter Android app connected to either sensor or both and exported one timestamped CSV per connected sensor. |
| Model comparison | The study compared MLP, CNN1D, GRU and LSTM for 12 classes. Each model classified 128-sample windows. |
| Model selection | CNN1D achieved **96.63% accuracy** and **0.9682 macro-F1** on the test split reported in the manuscript. The INT8 export is **21,880 bytes** (about 21.4 KiB). |

![Reported macro-F1 versus model size for MLP, CNN1D, GRU and LSTM](docs/model-size-vs-f1.png)

*Model comparison from the research manuscript. The reported results describe this experimental split.*

## Contributions

- **Kirill D. Prokopchuk** formulated the research objectives, reviewed the literature and prepared the manuscript.
- **Ruslan I. Sitdikov** built the device prototypes, developed the Android data recorder, trained and compared the models, and produced the plots and confusion matrices.

## Try the Android recorder

Use Flutter 3.44.0 with Dart 3.12 and an Android SDK. With a USB-debuggable Android phone connected, run the following from the repository root:

```bash
cd recorder
flutter pub get
flutter run
```

On the phone, grant the requested Bluetooth and location permissions. Connect the wrist sensor (`BMIH`), the leg sensor (`BMIL`), or both, then select **Start recording**. Select **Stop and save CSV** to write the files to `Documents/BMI160Records` on the phone. Recording requires compatible BMI160 peripherals with the prototype BLE firmware. The recorder UI can be opened without sensors.

Run the recorder smoke test from `recorder/` with `flutter test`. The [study notes](docs/study.md) describe the packet format, data availability and model input contract.
