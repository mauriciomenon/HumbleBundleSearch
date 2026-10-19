import Foundation

/// Quantas copias guardar e de quanto em quanto a completa (com capas).
/// Em app_prefs via PrefStore: o app e o agente launchd leem o mesmo.
public enum BackupPrefs {
    public static let fullEveryDaysKey = "backup.fullEveryDays"
    public static let keepFullKey = "backup.keepFull"
    public static let keepDailyKey = "backup.keepDaily"
    public static let keepSafetyKey = "backup.keepSafety"
    public static let maxGBKey = "backup.maxGB"
    public static let minFullKey = "backup.minFull"
    /// "AAAA-MM-DD" do ultimo aviso de copias acima do limite (um por dia).
    public static let lastOverWarnDayKey = "backup.lastOverWarnDay"
    /// Resumo do que o limite apagou na ultima rotacao (app ou agente), ate o app avisar.
    public static let lastLimitRemovedKey = "backup.lastLimitRemoved"
    /// Na copia diaria leve: marca que cover_blobs foi omitido (nao no banco principal).
    public static let coversOmittedKey = "backup.coversOmitted"

    /// Intervalo da copia completa (1…60); padrao 7.
    public static var fullEveryDays: Int { clamped(fullEveryDaysKey, 7, 1...60) }
    /// Completas guardadas (1…10); padrao 2.
    public static var keepFull: Int { clamped(keepFullKey, 2, 1...10) }
    /// Diarias leves guardadas (1…90); padrao 14.
    public static var keepDaily: Int { clamped(keepDailyKey, 14, 1...90) }
    /// De cada tipo de copia de seguranca (2…10); padrao 3. Minimo 2:
    /// restaurar A e depois B precisa guardar o estado de antes de A.
    public static var keepSafety: Int { clamped(keepSafetyKey, 3, 2...10) }
    /// Tamanho maximo da pasta de copias em GB (1…50); padrao 3.
    public static var maxGB: Int { clamped(maxGBKey, 3, 1...50) }
    /// Mesmo GB do ByteCountFormatter .file (10^9), para a tela bater com a regra.
    public static var maxBytes: Int64 { Int64(maxGB) * 1_000_000_000 }
    /// Completas que o limite nunca apaga (1…10); padrao 1. Nunca acima de
    /// keepFull: a rotacao ja apaga as completas alem dele.
    public static var minFull: Int { min(clamped(minFullKey, 1, 1...10), keepFull) }

    private static func clamped(_ key: String, _ def: Int, _ range: ClosedRange<Int>) -> Int {
        let v = PrefStore.shared.get(key, as: Int.self) ?? def
        return min(range.upperBound, max(range.lowerBound, v))
    }
}
