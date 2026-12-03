package fr.local.soustitres;
import android.app.Activity;
import android.content.Intent;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.media.projection.MediaProjectionManager;
import android.os.Bundle;
import android.view.Gravity;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;
import android.widget.Toast;
// Clic sur la tuile : un petit menu pour choisir le sens des sous-titres (le mode actif est coché)
public class Lanceur extends Activity {
    String choix = "ar-fr";

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        String actuel = Incrustation.enMarche ? Incrustation.sens : "off";

        LinearLayout boite = new LinearLayout(this);
        boite.setOrientation(LinearLayout.VERTICAL);
        boite.setGravity(Gravity.CENTER);
        boite.setPadding(60, 40, 60, 40);
        GradientDrawable fond = new GradientDrawable();
        fond.setColor(Color.argb(235, 20, 20, 24)); fond.setCornerRadius(28);
        boite.setBackground(fond);

        TextView titre = new TextView(this);
        titre.setText("Sous-titres  ·  الترجمة");
        titre.setTextColor(Color.WHITE); titre.setTextSize(30); titre.setTypeface(Typeface.DEFAULT_BOLD);
        titre.setGravity(Gravity.CENTER); titre.setPadding(0, 0, 0, 24);
        boite.addView(titre);

        Button a = bouton("Arabe syrien  →  Français", "عربي ← فرنسي", "ar-fr".equals(actuel));
        Button f = bouton("Français  →  Arabe", "فرنسي → عربي", "fr-ar".equals(actuel));
        Button o = bouton("Éteindre les sous-titres", "إيقاف", "off".equals(actuel));
        boite.addView(a); boite.addView(f); boite.addView(o);
        a.setOnClickListener(new View.OnClickListener() { public void onClick(View v) { choisir("ar-fr"); } });
        f.setOnClickListener(new View.OnClickListener() { public void onClick(View v) { choisir("fr-ar"); } });
        o.setOnClickListener(new View.OnClickListener() { public void onClick(View v) { choisir("off"); } });

        LinearLayout racine = new LinearLayout(this);
        racine.setGravity(Gravity.CENTER);
        racine.addView(boite, new LinearLayout.LayoutParams(900, LinearLayout.LayoutParams.WRAP_CONTENT));
        setContentView(racine);
        // le curseur de la télécommande commence sur le mode actif
        ("fr-ar".equals(actuel) ? f : "off".equals(actuel) ? o : a).requestFocus();
    }

    Button bouton(String texte, String arabe, boolean actif) {
        final Button bt = new Button(this);
        bt.setText((actif ? "✓  " : "") + texte + "\n" + arabe + (actif ? "   (actif)" : ""));
        bt.setAllCaps(false); bt.setTextSize(24);
        bt.setTextColor(Color.WHITE);
        bt.setTypeface(actif ? Typeface.DEFAULT_BOLD : Typeface.DEFAULT);
        final GradientDrawable g = new GradientDrawable(); g.setCornerRadius(18);
        g.setColor(actif ? Color.rgb(30, 110, 60) : Color.rgb(55, 55, 62));
        g.setStroke(5, Color.TRANSPARENT);
        bt.setBackground(g);
        bt.setPadding(30, 22, 30, 22);
        bt.setFocusable(true);
        bt.setOnFocusChangeListener(new View.OnFocusChangeListener() { public void onFocusChange(View v, boolean has) {
            g.setStroke(5, has ? Color.rgb(255, 225, 90) : Color.TRANSPARENT);
            bt.setScaleX(has ? 1.04f : 1f); bt.setScaleY(has ? 1.04f : 1f);
        } });
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.setMargins(0, 10, 0, 10); bt.setLayoutParams(lp);
        return bt;
    }

    void choisir(String s) {
        if ("off".equals(s)) {
            if (Incrustation.enMarche) stopService(new Intent(this, Incrustation.class));
            Toast.makeText(this, "Sous-titres : ÉTEINTS", Toast.LENGTH_SHORT).show();
            finish(); return;
        }
        Incrustation.sens = s;
        if (Incrustation.enMarche) { finish(); return; }
        choix = s;
        MediaProjectionManager mpm = (MediaProjectionManager) getSystemService(MEDIA_PROJECTION_SERVICE);
        startActivityForResult(mpm.createScreenCaptureIntent(), 1);
    }

    @Override protected void onActivityResult(int req, int res, Intent data) {
        if (res == RESULT_OK && data != null) {
            Incrustation.sens = choix;
            Intent i = new Intent(this, Incrustation.class);
            i.putExtra("code", res); i.putExtra("data", data);
            startForegroundService(i);
        } else {
            Toast.makeText(this, "Sous-titres : autorisation refusée", Toast.LENGTH_LONG).show();
        }
        finish();
    }
}
