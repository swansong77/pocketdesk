# Keep CameraX / MLKit barcode scanner & WebRTC classes intact under R8
-keep class androidx.camera.** { *; }
-keep class androidx.lifecycle.** { *; }
-keep class com.google.mlkit.** { *; }
-dontwarn com.google.mlkit.**
-keep class com.google.android.libraries.barhopper.** { *; }
-keep class dev.steenbakker.mobile_scanner.** { *; }
-keep class org.webrtc.** { *; }
-keep class com.cloudwebrtc.webrtc.** { *; }
