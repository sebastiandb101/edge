import SwiftUI
import Combine
import Foundation
import HealthKit

@main
struct OpenStrapWatchApp: App {
  @StateObject private var store = WatchStore.shared
  @StateObject private var training = Training()
  init() { WatchStore.shared.activate() }
  var body: some Scene {
    WindowGroup {
      TabView {
        ScrollView {
          VStack(spacing: 7) {
            Text("KAIROS").font(.caption2).tracking(2)
            if store.metrics.fresh {
              Glance(m: store.metrics)
            } else {
              Text("Sin datos recientes").font(.caption)
            }
            Button("Actualizar") { store.requestRefresh() }
          }
        }
        WorkoutView(model: training)
        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            Text("Informe").font(.headline)
            let m = store.metrics
            Text(m.fresh && !m.vitalsOnly && !m.coachLine.isEmpty ? m.coachLine : "Sin informe reciente").font(.caption)
            if m.fresh && m.updatedAt > 0 {
              Text(Date(timeIntervalSince1970: Double(m.updatedAt)),style:.relative).font(.caption2)
            }
          }
        }
      }.tabViewStyle(.page).onAppear { store.requestRefresh() }
    }
  }
}

struct Glance: View {
  let m: WatchMetrics
  let mint = Color(red:0.706,green:0.867,blue:0.745)
  let blue = Color(red:0.663,green:0.741,blue:0.945)
  let gold = Color(red:0.894,green:0.757,blue:0.604)
  func arc(_ value: Double, _ color: Color, _ inset: CGFloat) -> some View {
    ZStack {
      Circle().stroke(color.opacity(0.16),lineWidth:6)
      if value.isFinite && value > 0 {
        Circle().trim(from:0,to:CGFloat(min(value,1))).stroke(color,style:StrokeStyle(lineWidth:6,lineCap:.round)).rotationEffect(.degrees(-90))
      }
    }.padding(inset).accessibilityHidden(true)
  }
  var body: some View {
    VStack(spacing:4) {
      if !m.vitalsOnly {
        ZStack {
          arc(m.recoveryPending ? m.recoveryFrac : m.readinessFraction,mint,4)
          arc(m.sleepFraction,blue,14)
          arc(m.strainFraction,gold,24)
          Text(m.recoveryPending ? "…" : m.readiness < 0 ? "—" : m.readinessText).font(.title3.bold())
        }.frame(width:110,height:110)
        Text(m.recoveryPending ? (m.recoverySub.isEmpty ? "Calibrando" : m.recoverySub) : "Recuperación · \(m.readiness < 0 ? "—" : m.readinessText)").foregroundStyle(mint)
        Text("Carga · \(m.strain < 0 ? "—" : m.strainText)").foregroundStyle(gold)
      }
      Text("Sueño · \(m.sleepMin < 0 ? "—" : m.sleepText)").foregroundStyle(blue)
      if m.hrv >= 0 { Text("VFC · \(m.hrv) ms") }
      if m.rhr >= 0 { Text("Reposo · \(m.rhr) lpm") }
      if m.battPct >= 0 { Text("Banda · \(m.battPct)%") }
    }.font(.caption)
  }
}

struct WorkoutView: View {
  @ObservedObject var model: Training
  @State private var confirm = false
  var body: some View {
    ScrollView {
      VStack(spacing:7) {
        Text("Entrenamiento").font(.headline)
        if model.busy {
          ProgressView()
        } else if model.session != nil {
          TimelineView(.periodic(from:.now,by:1)) { tick in
            let seconds = Int(model.builder?.elapsedTime(at: tick.date) ?? 0)
            Text(String(format:"%02d:%02d",seconds/60,seconds%60)).font(.title2.monospacedDigit())
          }
          if let bpm = model.bpm { Text("\(bpm) lpm") }
          if let meters = model.meters { Text(String(format:"%.2f km",meters/1000)) }
          Button(model.paused ? "Reanudar" : "Pausar") { model.toggle() }
          Button("Finalizar") { confirm = true }.tint(.orange)
            .confirmationDialog("¿Finalizar y guardar en Salud?",isPresented:$confirm) {
              Button("Guardar") { model.finish() }
            }
        } else {
          Button("Carrera exterior") { model.start(.running) }
          Button("Fuerza") { model.start(.traditionalStrengthTraining) }
        }
        Text(model.status).font(.caption2)
      }
    }
  }
}

@MainActor
final class Training: NSObject, ObservableObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
  let health = HKHealthStore()
  @Published var session: HKWorkoutSession?
  var builder: HKLiveWorkoutBuilder?
  @Published var busy = false
  @Published var paused = false
  @Published var status = "Guarda la sesión en Salud."
  @Published var bpm: Int?
  @Published var meters: Double?
  var saving = false
  func start(_ sport: HKWorkoutActivityType) {
    guard session == nil, !busy else { return }
    guard HKHealthStore.isHealthDataAvailable() else { status = "Salud no disponible"; return }
    busy = true
    status = "Preparando sesión"
    Task {
      do {
        let workout = HKObjectType.workoutType()
        let read: Set<HKObjectType> = [workout, HKQuantityType(.heartRate), HKQuantityType(.distanceWalkingRunning), HKQuantityType(.activeEnergyBurned)]
        try await health.requestAuthorization(toShare:[workout],read:read)
        guard health.authorizationStatus(for:workout) == .sharingAuthorized else {
          reset("Falta permiso para guardar entrenamientos en Salud."); return
        }
        let config = HKWorkoutConfiguration()
        config.activityType = sport
        config.locationType = sport == .running ? .outdoor : .indoor
        let active = try HKWorkoutSession(healthStore:health,configuration:config)
        let live = active.associatedWorkoutBuilder()
        live.dataSource = HKLiveWorkoutDataSource(healthStore:health,workoutConfiguration:config)
        active.delegate = self
        live.delegate = self
        session = active
        builder = live
        let date = Date()
        active.startActivity(with:date)
        try await live.beginCollection(at:date)
        guard session === active else { return }
        busy = false
        status = sport == .running ? "Carrera exterior" : "Fuerza"
      } catch { reset("No se pudo iniciar. \(error.localizedDescription)") }
    }
  }
  func toggle() { if paused { session?.resume() } else { session?.pause() } }
  func finish() {
    guard let active = session, !busy else { return }
    busy = true
    status = "Guardando…"
    active.stopActivity(with:Date())
  }
  func reset(_ message:String) {
    session?.delegate = nil
    builder?.delegate = nil
    session?.end()
    session = nil
    builder = nil
    busy = false
    paused = false
    saving = false
    bpm = nil
    meters = nil
    status = message
  }
  nonisolated func workoutSession(_ workoutSession:HKWorkoutSession,didChangeTo newState:HKWorkoutSessionState,from oldState:HKWorkoutSessionState,date:Date) {
    Task { @MainActor in
      guard self.session === workoutSession, let live = self.builder else { return }
      self.paused = newState == .paused
      if newState == .ended && !self.saving { self.reset("Sesión interrumpida. Comprueba Salud."); return }
      guard newState == .stopped, !self.saving else { return }
      self.saving = true
      self.busy = true
      do {
        try await live.endCollection(at:date)
        let result = try await live.finishWorkout()
        guard self.session === workoutSession else { return }
        self.reset(result == nil ? "No se confirmó el guardado." : "Guardado en Salud.")
      } catch {
        if self.session === workoutSession { self.reset("No se guardó. \(error.localizedDescription)") }
      }
    }
  }
  nonisolated func workoutSession(_ workoutSession:HKWorkoutSession,didFailWithError error:Error) {
    Task { @MainActor in
      if self.session === workoutSession { self.reset(error.localizedDescription) }
    }
  }
  nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder:HKLiveWorkoutBuilder) {}
  nonisolated func workoutBuilder(_ workoutBuilder:HKLiveWorkoutBuilder,didCollectDataOf collectedTypes:Set<HKSampleType>) {
    Task { @MainActor in
      guard self.builder === workoutBuilder else { return }
      if let q = workoutBuilder.statistics(for:HKQuantityType(.heartRate))?.mostRecentQuantity() {
        self.bpm = Int(q.doubleValue(for:HKUnit.count().unitDivided(by:.minute())).rounded())
      }
      self.meters = workoutBuilder.statistics(for:HKQuantityType(.distanceWalkingRunning))?.sumQuantity()?.doubleValue(for:.meter())
    }
  }
}
