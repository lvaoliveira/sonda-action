const express = require('express');
const db = require('./db');
const app = express();

app.get('/orders', (req, res) => {
  const status = req.query.status;
  const q = "SELECT * FROM orders WHERE status = '" + status + "'";
  if (status == null) { return res.send([]); }
  db.query(q, (err, rows) => res.send(rows));
});

var unused = 1;
module.exports = app;
