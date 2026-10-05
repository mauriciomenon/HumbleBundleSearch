import SwiftUI
import LibraryCore

struct WorkDetailView: View {
    let work: WorkRow
    var model: LibraryModel
    @State private var copies: [CopyRow] = []
    @State private var seriesName = ""
    @State private var seriesVolume = ""
    @State private var mergeTarget: Int64 = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(work.title).font(.title2).bold()
                if let a = work.authors {
                    LabeledContent("Autores", value: a)
                }
                LabeledContent("Cópias", value: "\(work.copies)")
                if let b = work.bundles {
                    Text(b).font(.caption).foregroundStyle(.secondary)
                }

                Text("Coleção").font(.headline).padding(.top, 8)
                HStack {
                    TextField("Nome da coleção/série", text: $seriesName)
                        .textFieldStyle(.roundedBorder)
                    TextField("Vol.", text: $seriesVolume)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 56)
                    Button("Salvar") {
                        Task {
                            await model.assignSeries(
                                workId: work.id, name: seriesName,
                                volume: seriesVolume.isEmpty ? nil : seriesVolume)
                        }
                    }
                }

                Text("Cópias").font(.headline).padding(.top, 8)
                ForEach(copies) { c in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.remoteName)
                            Text("\(c.bundle) — \(c.purchasedAt?.prefix(10) ?? "")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Desvincular") {
                            Task { await model.unlinkItem(c.id) }
                        }
                        .help("Tira a cópia da edição — volta para a fila de enriquecimento")
                    }
                }

                Text("Mesclar").font(.headline).padding(.top, 8)
                HStack {
                    Picker("Obra a absorver", selection: $mergeTarget) {
                        Text("escolher…").tag(Int64(0))
                        ForEach(model.works.filter { $0.id != work.id }) {
                            Text($0.title).tag($0.id)
                        }
                    }
                    Button("Absorver nesta") {
                        Task { await model.mergeWork(from: mergeTarget, into: work.id) }
                    }
                    .disabled(mergeTarget == 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .task(id: model.dataVersion) {
            copies = (try? await model.db?.copiesOfWork(work.id)) ?? []
            if seriesName.isEmpty { seriesName = work.series ?? "" }
        }
    }
}
