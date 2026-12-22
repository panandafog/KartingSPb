import SwiftUI

enum DriverPreferences {
    static let layoutKey = "driverDisplay.layout"
    static let landscapeKey = "driverDisplay.landscape"
    static var keys: [String] { [layoutKey, landscapeKey] + DisplayLayout.allCases.map(\.fieldsKey) }
}

struct DriverDisplaySettings: View {
    @AppStorage(DriverPreferences.layoutKey) private var layout = DisplayLayout.classic
    @AppStorage(DriverPreferences.landscapeKey) private var landscape = true

    var body: some View {
        Form {
            Section {
                Toggle("Всегда горизонтально", isOn: $landscape)
                Picker("Макет", selection: $layout) {
                    ForEach(DisplayLayout.driving, id: \.self) { item in
                        Text(item.title).tag(item)
                    }
                }
            }
            Section {
                NavigationLink("Результаты на финише") {
                    Form { DisplayFieldSettings(layout: .finish) }
                        .navigationTitle("Результаты на финише")
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
            if layout == .classic {
                Section {
                    Text("В центре — последний круг. Ниже — лучший круг, разница с предыдущим и место.")
                }
            } else {
                DisplayFieldSettings(layout: layout).id(layout)
            }
        }
        .navigationTitle("Экран пилота")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct DisplayFieldSettings: View {
    let layout: DisplayLayout
    @AppStorage private var stored: String

    init(layout: DisplayLayout) {
        self.layout = layout
        _stored = AppStorage(wrappedValue: "", layout.fieldsKey)
    }

    var body: some View {
        Section("Пример") {
            DisplayPanel(layout: layout, readings: .sample)
                .aspectRatio(2.15, contentMode: .fit)
                .listRowInsets(EdgeInsets())
        }
        Section {
            ForEach(layout.defaults.indices, id: \.self) { index in
                Picker("Поле \(index + 1)", selection: selection(index)) {
                    ForEach(layout.choices, id: \.self) { field in
                        Text(field.title).tag(field)
                    }
                }
            }
            Button("Сбросить макет") { stored = "" }
                .disabled(stored.isEmpty)
        } footer: {
            Text("Если показатель уже выбран, поля поменяются местами. Показатели без данных скрываются.")
        }
    }

    private func selection(_ index: Int) -> Binding<DisplayField> {
        Binding {
            layout.fields(stored)[index]
        } set: { field in
            var fields = layout.fields(stored)
            if let other = fields.firstIndex(of: field) {
                fields.swapAt(index, other)
            } else {
                fields[index] = field
            }
            stored = fields.map(\.rawValue).joined(separator: ",")
        }
    }
}
