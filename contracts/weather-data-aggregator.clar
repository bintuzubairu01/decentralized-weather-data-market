;; Weather Data Aggregator Contract
;; Collects, validates, and manages weather data from distributed sensors

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_NOT_AUTHORIZED (err u100))
(define-constant ERR_INVALID_DATA (err u101))
(define-constant ERR_DATA_NOT_FOUND (err u102))
(define-constant ERR_SENSOR_EXISTS (err u103))
(define-constant ERR_SENSOR_NOT_FOUND (err u104))
(define-constant ERR_INVALID_COORDINATES (err u105))
(define-constant ERR_CONSENSUS_FAILED (err u106))

;; Data structures
(define-map weather-data 
  { sensor-id: (string-ascii 32), timestamp: uint }
  {
    temperature: int,
    humidity: uint,
    pressure: uint,
    wind-speed: uint,
    precipitation: uint,
    latitude: int,
    longitude: int,
    quality-score: uint,
    validated: bool
  }
)

(define-map sensor-registry
  { sensor-id: (string-ascii 32) }
  {
    owner: principal,
    location-name: (string-ascii 64),
    latitude: int,
    longitude: int,
    registration-time: uint,
    active: bool,
    total-submissions: uint,
    quality-rating: uint
  }
)

(define-map data-validation
  { data-hash: (buff 32) }
  {
    validators: (list 10 principal),
    consensus-count: uint,
    validation-complete: bool,
    final-quality-score: uint
  }
)

(define-map daily-aggregates
  { location-hash: (buff 32), date: uint }
  {
    avg-temperature: int,
    avg-humidity: uint,
    avg-pressure: uint,
    total-precipitation: uint,
    data-points: uint,
    quality-score: uint
  }
)

;; Data variables
(define-data-var contract-admin principal CONTRACT_OWNER)
(define-data-var total-sensors uint u0)
(define-data-var total-data-points uint u0)
(define-data-var validation-threshold uint u3)
(define-data-var quality-minimum uint u70)

;; Authorization check
(define-private (is-authorized (user principal))
  (or 
    (is-eq user (var-get contract-admin))
    (is-eq user CONTRACT_OWNER)
  )
)

;; Sensor registration functions
(define-public (register-sensor 
    (sensor-id (string-ascii 32))
    (location-name (string-ascii 64))
    (latitude int)
    (longitude int)
  )
  (begin
    (asserts! (and (> latitude -90000000) (< latitude 90000000)) ERR_INVALID_COORDINATES)
    (asserts! (and (> longitude -180000000) (< longitude 180000000)) ERR_INVALID_COORDINATES)
    (asserts! (is-none (map-get? sensor-registry { sensor-id: sensor-id })) ERR_SENSOR_EXISTS)
    
    (map-set sensor-registry 
      { sensor-id: sensor-id }
      {
        owner: tx-sender,
        location-name: location-name,
        latitude: latitude,
        longitude: longitude,
        registration-time: block-height,
        active: true,
        total-submissions: u0,
        quality-rating: u100
      }
    )
    
    (var-set total-sensors (+ (var-get total-sensors) u1))
    (ok sensor-id)
  )
)

;; Submit weather data
(define-public (submit-weather-data
    (sensor-id (string-ascii 32))
    (temperature int)
    (humidity uint)
    (pressure uint)
    (wind-speed uint)
    (precipitation uint)
  )
  (let 
    (
      (sensor-info (unwrap! (map-get? sensor-registry { sensor-id: sensor-id }) ERR_SENSOR_NOT_FOUND))
      (timestamp block-height)
    )
    (asserts! (get active sensor-info) ERR_SENSOR_NOT_FOUND)
    (asserts! (is-eq tx-sender (get owner sensor-info)) ERR_NOT_AUTHORIZED)
    (asserts! (and (<= humidity u100) (<= pressure u110000) (<= wind-speed u50000)) ERR_INVALID_DATA)
    
    ;; Store weather data
    (map-set weather-data
      { sensor-id: sensor-id, timestamp: timestamp }
      {
        temperature: temperature,
        humidity: humidity,
        pressure: pressure,
        wind-speed: wind-speed,
        precipitation: precipitation,
        latitude: (get latitude sensor-info),
        longitude: (get longitude sensor-info),
        quality-score: u0,
        validated: false
      }
    )
    
    ;; Update sensor statistics
    (map-set sensor-registry
      { sensor-id: sensor-id }
      (merge sensor-info { total-submissions: (+ (get total-submissions sensor-info) u1) })
    )
    
    (var-set total-data-points (+ (var-get total-data-points) u1))
    (ok timestamp)
  )
)

;; Validate data through consensus
(define-public (validate-data
    (sensor-id (string-ascii 32))
    (timestamp uint)
    (quality-score uint)
  )
  (let
    (
      (data-entry (unwrap! (map-get? weather-data { sensor-id: sensor-id, timestamp: timestamp }) ERR_DATA_NOT_FOUND))
      (data-hash (keccak256 (unwrap-panic (to-consensus-buff? (+ (* (len sensor-id) u1000000) timestamp)))))
      (existing-validation (default-to 
        { validators: (list), consensus-count: u0, validation-complete: false, final-quality-score: u0 }
        (map-get? data-validation { data-hash: data-hash })
      ))
    )
    (asserts! (not (get validated data-entry)) ERR_INVALID_DATA)
    (asserts! (and (>= quality-score u1) (<= quality-score u100)) ERR_INVALID_DATA)
    (asserts! (is-none (index-of (get validators existing-validation) tx-sender)) ERR_NOT_AUTHORIZED)
    
    (let
      (
        (new-validators (unwrap! (as-max-len? (append (get validators existing-validation) tx-sender) u10) ERR_CONSENSUS_FAILED))
        (new-consensus-count (+ (get consensus-count existing-validation) u1))
        (validation-complete (>= new-consensus-count (var-get validation-threshold)))
        (avg-quality (if validation-complete (/ (+ (* (get final-quality-score existing-validation) (get consensus-count existing-validation)) quality-score) new-consensus-count) quality-score))
      )
      
      (map-set data-validation
        { data-hash: data-hash }
        {
          validators: new-validators,
          consensus-count: new-consensus-count,
          validation-complete: validation-complete,
          final-quality-score: avg-quality
        }
      )
      
      (if validation-complete
        (begin
          (map-set weather-data
            { sensor-id: sensor-id, timestamp: timestamp }
            (merge data-entry { quality-score: avg-quality, validated: true })
          )
          (ok { validated: true, quality-score: avg-quality })
        )
        (ok { validated: false, quality-score: u0 })
      )
    )
  )
)

;; Aggregate daily data for a location
(define-public (aggregate-daily-data
    (location-hash (buff 32))
    (date uint)
    (data-points (list 50 { sensor-id: (string-ascii 32), timestamp: uint }))
  )
  (let
    (
      (aggregated-data (fold aggregate-data-point data-points 
        { temp-sum: 0, humidity-sum: u0, pressure-sum: u0, precip-sum: u0, count: u0, quality-sum: u0 }
      ))
      (point-count (get count aggregated-data))
    )
    (asserts! (> point-count u0) ERR_INVALID_DATA)
    
    (map-set daily-aggregates
      { location-hash: location-hash, date: date }
      {
        avg-temperature: (/ (get temp-sum aggregated-data) (to-int point-count)),
        avg-humidity: (/ (get humidity-sum aggregated-data) point-count),
        avg-pressure: (/ (get pressure-sum aggregated-data) point-count),
        total-precipitation: (get precip-sum aggregated-data),
        data-points: point-count,
        quality-score: (/ (get quality-sum aggregated-data) point-count)
      }
    )
    
    (ok point-count)
  )
)

;; Helper function for data aggregation
(define-private (aggregate-data-point
    (data-point { sensor-id: (string-ascii 32), timestamp: uint })
    (accumulator { temp-sum: int, humidity-sum: uint, pressure-sum: uint, precip-sum: uint, count: uint, quality-sum: uint })
  )
  (match (map-get? weather-data data-point)
    weather-entry
      (if (get validated weather-entry)
        {
          temp-sum: (+ (get temp-sum accumulator) (get temperature weather-entry)),
          humidity-sum: (+ (get humidity-sum accumulator) (get humidity weather-entry)),
          pressure-sum: (+ (get pressure-sum accumulator) (get pressure weather-entry)),
          precip-sum: (+ (get precip-sum accumulator) (get precipitation weather-entry)),
          count: (+ (get count accumulator) u1),
          quality-sum: (+ (get quality-sum accumulator) (get quality-score weather-entry))
        }
        accumulator
      )
    accumulator
  )
)

;; Read-only functions
(define-read-only (get-weather-data (sensor-id (string-ascii 32)) (timestamp uint))
  (map-get? weather-data { sensor-id: sensor-id, timestamp: timestamp })
)

(define-read-only (get-sensor-info (sensor-id (string-ascii 32)))
  (map-get? sensor-registry { sensor-id: sensor-id })
)

(define-read-only (get-daily-aggregate (location-hash (buff 32)) (date uint))
  (map-get? daily-aggregates { location-hash: location-hash, date: date })
)

(define-read-only (get-validation-status (data-hash (buff 32)))
  (map-get? data-validation { data-hash: data-hash })
)

(define-read-only (get-contract-stats)
  {
    total-sensors: (var-get total-sensors),
    total-data-points: (var-get total-data-points),
    validation-threshold: (var-get validation-threshold),
    quality-minimum: (var-get quality-minimum)
  }
)

;; Admin functions
(define-public (set-validation-threshold (new-threshold uint))
  (begin
    (asserts! (is-authorized tx-sender) ERR_NOT_AUTHORIZED)
    (asserts! (and (>= new-threshold u1) (<= new-threshold u10)) ERR_INVALID_DATA)
    (var-set validation-threshold new-threshold)
    (ok new-threshold)
  )
)

(define-public (set-quality-minimum (new-minimum uint))
  (begin
    (asserts! (is-authorized tx-sender) ERR_NOT_AUTHORIZED)
    (asserts! (and (>= new-minimum u1) (<= new-minimum u100)) ERR_INVALID_DATA)
    (var-set quality-minimum new-minimum)
    (ok new-minimum)
  )
)

(define-public (deactivate-sensor (sensor-id (string-ascii 32)))
  (let
    (
      (sensor-info (unwrap! (map-get? sensor-registry { sensor-id: sensor-id }) ERR_SENSOR_NOT_FOUND))
    )
    (asserts! (is-authorized tx-sender) ERR_NOT_AUTHORIZED)
    
    (map-set sensor-registry
      { sensor-id: sensor-id }
      (merge sensor-info { active: false })
    )
    (ok sensor-id)
  )
)


