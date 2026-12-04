# ML Kit (QR scanner) creates its component registrars by reflection.
-keep class com.google.mlkit.** extends java.lang.Object { <init>(); }
-keep class * implements com.google.firebase.components.ComponentRegistrar { <init>(); }
